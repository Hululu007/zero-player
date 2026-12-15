import 'dart:convert';
import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/publications/application/cloud_resource_download.dart';
import 'package:zero_player/features/publications/data/cloud_drive_accounts.dart';
import 'package:zero_player/features/publications/data/publication_http.dart';
import 'package:zero_player/features/publications/data/publication_share.dart';
import 'package:zero_player/features/publications/domain/publication.dart';

import '../../test_support/publication_catalogue_fixture.dart';

const _api = 'drive-pc.quark.cn';
const _cdn = 'dl-pc-fixture.pds.quark.cn';
const _file = {'fid': 'owned', 'file_name': '文件.txt', 'dir': false, 'size': 4};

void main() {
  for (final refusal in ['none', 'detail', 'download', 'changed']) {
    test('Publication Quark guest first and bounded login retry: $refusal', () {
      final link = Uri.https('pan.quark.cn', '/s/redbook');
      const visitorHost = 'dl-guest-test.drive.quark.cn';
      const name = '红楼梦.epub';
      final calls = <String>[];
      final accounts = CloudDriveAccounts()..useQuark('__pus=one; __puus=test');
      final token = CancellationToken();
      return withPublicationCatalogue(
        (_) async {
          final network = MediaHttpClient();
          addTearDown(network.close);
          final http = PublicationHttp(network, authorize: (_) {});
          final shares = PublicationShareResolver(
            http,
            cloudAccounts: accounts,
          );
          final selected = (await shares.inspect(link, null, token)).single;
          expect(selected.name, name);
          final candidate = AcquisitionCandidate(
            source: 'manual',
            link: link,
            format: PublicationFormat.epub,
          ).withSharedFile(selected);
          final resolving = shares.resolve(candidate, null, null, token);
          if (refusal == 'changed') {
            await expectLater(
              resolving,
              throwsA(
                isA<PublicationFailure>().having(
                  (e) => e.problem,
                  'problem',
                  PublicationProblem.invalid,
                ),
              ),
            );
            expect(calls, ['guest', 'guest', 'account']);
            return;
          }
          final download = await resolving;
          final response = await http.openDownload(download, token);
          expect(await utf8.decoder.bind(response.body).join(), 'book');
          expect(calls, switch (refusal) {
            'none' => ['guest', 'guest'],
            'detail' => ['guest', 'account', 'guest', 'account'],
            _ => ['guest', 'guest', 'account'],
          });
          expect(
            () => download.scope!(Uri.https('example.org', '/book')),
            throwsA(isA<PublicationFailure>()),
          );
          if (refusal != 'none') {
            accounts.clearQuark();
            expect(download.guest!.forAddress(download.uri), isNull);
          }
        },
        host: _api,
        extraHosts: const {visitorHost, _cdn},
        respond: (request) async {
          final response = request.response;
          final auth = request.headers.value('cookie') != null;
          if (auth) {
            expect(request.headers.value('cookie'), '__pus=one; __puus=test');
          }
          final mode = auth ? 'account' : 'guest';
          final op = request.uri.pathSegments.last;
          if (!auth &&
              (op == refusal || (refusal == 'changed' && op == 'download'))) {
            response
              ..statusCode = 400
              ..headers.contentType = ContentType.json
              ..write(jsonEncode({'code': 23018, 'status': 400}));
          } else {
            switch (op) {
              case 'token':
                calls.add(mode);
                _json(response, {'stoken': mode});
              case 'detail':
                expect(request.uri.queryParameters['stoken'], mode);
                _json(response, {
                  'list': [
                    {
                      'fid': 'novel',
                      'file_name': name,
                      'size': auth && refusal == 'changed' ? 8 : 4,
                      'share_fid_token': 'selected',
                    },
                  ],
                });
              case 'download':
                final body = jsonDecode(
                  await utf8.decoder.bind(request).join(),
                );
                expect(body['pwd_id'], 'redbook');
                expect(body['stoken'], mode);
                expect(body['fids'], ['novel']);
                expect(body['fids_token'], ['selected']);
                _json(response, [
                  {
                    'fid': 'novel',
                    'download_url': Uri.https(
                      auth ? _cdn : visitorHost,
                      '/book',
                    ).toString(),
                  },
                ]);
              case 'book':
                expect(auth, refusal != 'none');
                response.write('book');
              default:
                fail('Unexpected route: $op');
            }
          }
          await response.close();
        },
      );
    });
  }

  test('Quark reuses a provider-issued guest cookie when resolving a link', () {
    const cdn = 'dl-guest-fixture.drive.quark.cn';
    return withPublicationCatalogue(
      (_) async {
        final network = MediaHttpClient();
        addTearDown(network.close);
        final http = PublicationHttp(network, authorize: (_) {});
        final shares = PublicationShareResolver(http);
        final link = Uri.https('pan.quark.cn', '/s/fixture');
        final token = CancellationToken();
        final file = (await shares.inspectResources(link, null, token)).single;
        final download = await shares.resolveResource(link, file, null, token);
        final response = await http.open(
          download.uri,
          token,
          scope: download.scope,
          guest: download.guest,
        );
        expect(await utf8.decoder.bind(response.body).join(), 'test');
        expect(download.guest!.forAddress(Uri.https(_api, '/')), isNull);
      },
      host: _api,
      extraHosts: const {cdn},
      respond: (request) async {
        final response = request.response;
        switch (request.uri.pathSegments.last) {
          case 'token':
            expect(request.cookies, isEmpty);
            response.cookies.addAll([
              Cookie('__pugs', 'issued-guest')
                ..domain = '.quark.cn'
                ..path = '/'
                ..secure = true,
              Cookie('__pus', 'ignored')..domain = '.quark.cn',
            ]);
            _json(response, {'stoken': 'guest-ticket'});
          case 'detail':
            _json(response, {
              'list': [
                {..._file, 'share_fid_token': 'file-ticket'},
                {..._file, 'share_fid_token': 'file-ticket'},
              ],
            });
          case 'download':
          case 'sample':
            expect(request.cookies.single.name, '__pugs');
            expect(request.cookies.single.value, 'issued-guest');
            if (request.uri.pathSegments.last == 'download') {
              _json(response, [
                {..._file, 'download_url': 'https://$cdn/sample'},
              ]);
            } else {
              response.write('test');
            }
          default:
            response.statusCode = HttpStatus.notFound;
        }
        await response.close();
      },
    );
  });

  test(
    'Quark 23018 reports the guest limit and keeps the account separate',
    () {
      return withPublicationCatalogue(
        (_) async {
          final network = MediaHttpClient();
          addTearDown(network.close);
          final accounts = CloudDriveAccounts()
            ..useQuark('__pus=account; __puus=session');
          final shares = PublicationShareResolver(
            PublicationHttp(network, authorize: (_) {}),
            cloudAccounts: accounts,
          );
          final link = Uri.https('pan.quark.cn', '/s/fixture');
          final token = CancellationToken();
          final file = (await shares.inspectResources(
            link,
            null,
            token,
          )).single;
          await expectLater(
            shares.resolveResource(link, file, null, token),
            throwsA(
              isA<PublicationFailure>().having(
                (failure) => failure.problem,
                'problem',
                PublicationProblem.guestLimit,
              ),
            ),
          );
        },
        host: _api,
        respond: (request) async {
          expect(request.cookies, isEmpty);
          final response = request.response;
          switch (request.uri.pathSegments.last) {
            case 'token':
              _json(response, {'stoken': 'guest-ticket'});
            case 'detail':
              _json(response, {
                'list': [
                  {..._file, 'share_fid_token': 'file-ticket'},
                ],
              });
            case 'download':
              response
                ..statusCode = HttpStatus.badRequest
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'code': 23018, 'status': 400}));
            default:
              response.statusCode = HttpStatus.notFound;
          }
          await response.close();
        },
      );
    },
  );

  test(
    'a Quark account reads its own saved file and keeps cookies scoped',
    () async {
      final accounts = CloudDriveAccounts();
      accounts.useQuark('__pus=account; __puus=session; unrelated=ignored');
      expect(
        () => accounts.useQuark('__puus=incomplete'),
        throwsFormatException,
      );
      final directory = await Directory.systemTemp.createTemp('quark-account-');
      addTearDown(() => directory.delete(recursive: true));
      final previous = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = _Picker(directory.path);
      addTearDown(() => FileSelectorPlatform.instance = previous);

      for (final redirect in [true, false]) {
        await withPublicationCatalogue(
          (fixture) async {
            final network = MediaHttpClient();
            try {
              final shares = PublicationShareResolver(
                PublicationHttp(network, authorize: (_) {}),
                cloudAccounts: accounts,
              );
              final service = CloudResourceDownload(shares, (_) {});
              final save = service.saveQuarkAccountFile(
                '/资料/文件.txt',
                accounts.quark!,
                (_) {},
              );
              if (redirect) {
                await expectLater(
                  save,
                  throwsA(
                    isA<PublicationFailure>().having(
                      (failure) => failure.problem,
                      'problem',
                      PublicationProblem.unsupported,
                    ),
                  ),
                );
                expect(await directory.list().toList(), isEmpty);
              } else {
                final saved = (await save)!;
                expect(await File(saved.path).readAsString(), 'test');
              }
              expect(fixture.requests.map((uri) => uri.host), [
                _api,
                _api,
                _api,
                _cdn,
              ]);
            } finally {
              network.close();
            }
          },
          host: _api,
          extraHosts: const {_cdn, 'external.example.com'},
          respond: (request) => _respond(request, redirect),
        );
      }
      accounts.clear();
      expect(accounts.quark, isNull);
    },
  );
}

Future<void> _respond(HttpRequest request, bool redirect) async {
  final response = request.response;
  expect(
    request.cookies.map((cookie) => '${cookie.name}=${cookie.value}'),
    unorderedEquals(['__pus=account', '__puus=session']),
  );
  switch (request.uri.path) {
    case '/1/clouddrive/file/sort':
      final parent = request.uri.queryParameters['pdir_fid'];
      _json(response, {
        'list': [
          if (parent == '0')
            {'fid': 'folder', 'file_name': '资料', 'dir': true}
          else if (parent == 'folder')
            _file,
        ],
      });
    case '/1/clouddrive/file/download':
      expect(jsonDecode(await utf8.decoder.bind(request).join()), {
        'fids': ['owned'],
      });
      _json(response, [
        {..._file, 'download_url': 'https://$_cdn/sample'},
      ]);
    case '/sample' when redirect:
      response.statusCode = HttpStatus.found;
      response.headers.set('location', 'https://external.example.com/file');
    case '/sample':
      response.contentLength = 4;
      response.write('test');
    default:
      response.statusCode = HttpStatus.notFound;
  }
  await response.close();
}

void _json(HttpResponse response, Object data) {
  response.headers.contentType = ContentType.json;
  response.write(jsonEncode({'code': 0, 'status': 200, 'data': data}));
}

final class _Picker extends FileSelectorPlatform {
  _Picker(this.path);
  final String path;

  @override
  Future<String?> getDirectoryPath({
    String? initialDirectory,
    String? confirmButtonText,
  }) async => path;
}

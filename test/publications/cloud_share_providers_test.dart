import 'dart:convert';
import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/publications/application/cloud_resource_download.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/publications/data/cloud_drive_accounts.dart';
import 'package:zero_player/features/publications/data/cloud_resource_search.dart';
import 'package:zero_player/features/publications/data/cloud_shared_file.dart';
import 'package:zero_player/features/publications/data/publication_http.dart';
import 'package:zero_player/features/publications/data/publication_share.dart';
import 'package:zero_player/features/publications/domain/publication.dart';
import 'package:zero_player/features/publications/domain/share_text.dart';

import '../../test_support/publication_catalogue_fixture.dart';

void main() {
  _shareMetadataTests();
  _mobileDriveTests();
  _sessionAndBatchTests();
}

void _shareMetadataTests() {
  test(
    'Replacing a Quark login revokes earlier requests only after validation',
    () {
      final accounts = CloudDriveAccounts()
        ..useQuark('__pus=one; __puus=first');
      final api = Uri.https('drive-pc.quark.cn', '/');
      final previous = accounts.quark!;
      final pending = previous.forOrigin(api);
      expect(() => accounts.useQuark('__pus=invalid'), throwsFormatException);
      expect(pending.forAddress(api), contains('__puus=first'));
      accounts.useQuark('__pus=two; __puus=second');
      expect(pending.forAddress(api), isNull);
      expect(() => previous.forOrigin(api), _problem(PublicationProblem.login));
      expect(
        accounts.quark!.forOrigin(api).forAddress(api),
        contains('__puus=second'),
      );
    },
  );

  test('Only known file types open directly on Windows', () {
    expect(canOpenCloudFile('book.EPUB'), isTrue);
    for (final path in ['book.pdf.cmd', 'a.lnk', 'a.exe', 'file']) {
      expect(canOpenCloudFile(path), isFalse);
    }
  });

  test(
    'Lanzou reports a rejected code before interpreting an empty page and marks capped previews',
    () {
      final link = Uri.https('www.lanzou.com', '/bTest');
      var rejected = true;
      return _withShares(
        (shares, _) async {
          await expectLater(
            shares.inspectTree(link, 'bad1', CancellationToken()),
            _problem(PublicationProblem.shareCode),
          );
          rejected = false;
          final listing = await shares.inspectTree(
            link,
            'abcd',
            CancellationToken(),
            preview: true,
          );
          expect(listing.files, hasLength(6));
          expect(listing.truncated, isTrue);
        },
        host: link.host,
        respond: (request) async {
          if (request.method == 'GET') {
            request.response
              ..headers.contentType = ContentType.html
              ..write(
                "<script>'filemoreajax.php'; var lx=1;var fid=1;var t=2;var k=3;</script>",
              );
            await request.response.close();
          } else {
            await _respond(request, {
              'zt': rejected ? 3 : 1,
              'text': rejected
                  ? []
                  : List.generate(
                      8,
                      (i) => {'id': 'iFile$i', 'name': 'x$i.txt'},
                    ),
            });
          }
        },
      );
    },
  );

  test(
    'Tianyi and Mobile share identifiers survive paste and search deduplication',
    () {
      final h5 = publicationShareInputs(
        'https://h5.cloud.189.cn/share.html#/t/abcdefgh?accessCode=xy23',
      ).single;
      expect(h5.code, 'xy23');
      final mobile = publicationShareInputs(
        'https://caiyun.139.com/shareweb/#/w/i/abcdefgh?pwd=ab12',
      ).single;
      expect(
        mobile.link.toString(),
        'https://yun.139.com/shareweb/#/w/i/abcdefgh',
      );
      expect(mobile.code, 'ab12');
      String key(Uri link) =>
          CloudSearchHit(title: 'T', link: link, source: 'S').key;
      expect(
        key(mobile.link),
        key(
          Uri.parse('https://caiyun.139.com/shareweb/#/w/i/abcdefgh?pwd=1234'),
        ),
      );
      expect(
        key(mobile.link),
        isNot(key(Uri.parse('https://yun.139.com/shareweb/#/w/i/different'))),
      );
      final tianyi = publicationShareInputs(
        'https://cloud.189.cn/web/share?code=abcdefgh&accessCode=cd34',
      ).single;
      expect(tianyi.link.toString(), 'https://cloud.189.cn/t/abcdefgh');
      expect(tianyi.code, 'cd34');
      expect(
        key(tianyi.link),
        key(Uri.parse('https://h5.cloud.189.cn/share.html#/t/abcdefgh')),
      );
    },
  );

  test(
    'Tianyi verifies the code, maps nested files and scopes authorization',
    () {
      final link = Uri.https('cloud.189.cn', '/web/share', {
        'code': 'abcdefgh',
      });
      const credential = 'tianyi-fixture-access-token';
      var downloadCalls = 0;
      return _withShares(
        (shares, accounts) async {
          await expectLater(
            shares.inspectTree(link, null, CancellationToken()),
            _problem(PublicationProblem.shareCode),
          );
          final tree = await shares.inspectTree(
            link,
            'ab12',
            CancellationToken(),
          );
          expect(tree.truncated, isFalse);
          final item = tree.files.single;
          expect(item.folders, ['reference']);
          expect(item.file, (name: 'test.pdf', id: '10:34', bytes: 52));
          await expectLater(
            shares.resolveResource(
              link,
              item.file,
              'ab12',
              CancellationToken(),
            ),
            _problem(PublicationProblem.login),
          );
          accounts.useTianyi(credential);
          final download = await shares.resolveResource(
            link,
            item.file,
            'ab12',
            CancellationToken(),
          );
          expect(download.uri.host, 'download.cloud.189.cn');
          expect(download.guest, isNull);
          expect(downloadCalls, 1);
          expect(
            () => download.scope!(
              Uri.https('download.cloud.189.cn.example.org', '/file'),
            ),
            _problem(PublicationProblem.unsupported),
          );
        },
        host: 'api.cloud.189.cn',
        respond: (request) async {
          final query = request.uri.queryParameters;
          switch (request.uri.path) {
            case '/open/share/getShareInfoByCodeV2.action':
              expect(request.headers.value('AccessToken'), isNull);
              expect(request.method, 'POST');
              expect(
                Uri.splitQueryString(await utf8.decoder.bind(request).join()),
                {'shareCode': 'abcdefgh'},
              );
              return _respond(request, {
                'res_code': 0,
                'fileId': '1',
                'fileName': 'root',
                'shareMode': 1,
                'needAccessCode': 1,
                'isFolder': true,
              });
            case '/open/share/checkAccessCode.action':
              expect(request.headers.value('AccessToken'), isNull);
              final form = Uri.splitQueryString(
                await utf8.decoder.bind(request).join(),
              );
              expect(form['accessCode'], 'ab12');
              expect(form['uuid'], matches(RegExp(r'^[a-f0-9]{32}$')));
              return _respond(request, {'res_code': 0, 'shareId': 345});
            case '/open/share/listShareDir.action':
              expect(request.headers.value('AccessToken'), isNull);
              expect(query['shareId'], '345');
              expect(query['accessCode'], 'ab12');
              return _respond(request, {
                'res_code': 0,
                'fileListAO': {
                  'count': 1,
                  if (query['fileId'] == '1')
                    'folderList': [
                      {'id': 10, 'name': 'reference'},
                    ]
                  else
                    'fileList': [
                      {'id': 34, 'name': 'test.pdf', 'size': 52},
                    ],
                },
              });
            case '/open/file/getFileDownloadUrl.action':
              downloadCalls++;
              expect(request.headers.value('AccessToken'), credential);
              expect(
                request.headers.value('Signature'),
                matches(RegExp(r'^[0-9a-f]{32}$')),
              );
              expect(query, {'fileId': '34', 'shareId': '345', 'dt': '1'});
              return _respond(request, {
                'res_code': 0,
                'fileDownloadUrl': 'https://download.cloud.189.cn/file',
              });
            default:
              throw StateError('Unexpected Tianyi request');
          }
        },
      );
    },
  );
}

void _mobileDriveTests() {
  test(
    'Mobile follows pages and uses the selected file only with its account',
    () {
      final link = Uri.parse('https://yun.139.com/shareweb/#/w/i/abcdefgh');
      const authorization = 'Basic c2FtcGxlLWF1dGhvcml6YXRpb24=';
      final firstOffsets = <int>[];
      return _withShares(
        (shares, accounts) async {
          final tree = await shares.inspectTree(
            link,
            'ab12',
            CancellationToken(),
          );
          expect(tree.truncated, isFalse);
          expect(firstOffsets.take(2), [1, 51]);
          final item = tree.files.last;
          expect(item.folders, ['sub']);
          expect(item.file, (name: 'test.txt', id: 'child:second', bytes: 257));
          await expectLater(
            shares.resolveResource(
              link,
              item.file,
              'ab12',
              CancellationToken(),
            ),
            _problem(PublicationProblem.login),
          );
          accounts.useMobile('13000000000', authorization);
          final download = await shares.resolveResource(
            link,
            item.file,
            'ab12',
            CancellationToken(),
          );
          expect(download.uri.host, 'cdn.yun.139.com');
          expect(download.guest, isNull);
          expect(
            () => download.scope!(Uri.https('example.org', '/file')),
            _problem(PublicationProblem.unsupported),
          );
        },
        host: 'share-kd-njs.yun.139.com',
        respond: (request) async {
          final payload =
              jsonDecode(await utf8.decoder.bind(request).join()) as Map;
          switch (request.uri.pathSegments.last) {
            case 'getOutLinkInfoV6':
              expect(request.headers.value('authorization'), isNull);
              final input = payload['getOutLinkInfoReq'] as Map;
              final folder = input['pCaID'];
              final offset = input['bNum'] as int;
              if (folder == 'root') firstOffsets.add(offset);
              expect(input['linkID'], 'abcdefgh');
              expect(input['passwd'], 'ab12');
              return _respond(request, {
                'resultCode': '0',
                'data': {
                  'nodNum': folder == 'root' ? 51 : 1,
                  if (folder == 'root' && offset == 1)
                    'coLst': [
                      for (var n = 0; n < 50; n++)
                        {'coID': 'f$n', 'coName': 'file$n.txt', 'coSize': 1},
                    ]
                  else if (folder == 'root')
                    'caLst': [
                      {'caID': 'child', 'caName': 'sub'},
                    ]
                  else
                    'coLst': [
                      {'coID': 'second', 'coName': 'test.txt', 'coSize': '257'},
                    ],
                },
              });
            case 'getContentInfoFromOutLink':
              expect(request.headers.value('authorization'), isNull);
              return _respond(request, {
                'resultCode': '0',
                'data': {
                  'contentInfo': {'presentURL': 'https://yun.139.com/preview'},
                },
              });
            case 'dlFromOutLinkV3':
              expect(request.headers.value('authorization'), authorization);
              expect(payload['dlFromOutLinkReqV3'], {
                'account': '13000000000',
                'linkID': 'abcdefgh',
                'passwd': 'ab12',
                'coIDLst': {
                  'item': ['second'],
                },
              });
              return _respond(request, {
                'resultCode': '0',
                'data': {
                  'extInfo': {'cdnDownloadUrl': 'https://cdn.yun.139.com/file'},
                },
              });
            default:
              throw StateError('Unexpected Mobile request');
          }
        },
      );
    },
  );

  test('123 Cloud uses fresh metadata and reports sharing quota', () {
    final link = Uri.https('www.123pan.cn', '/s/abcdefgh.html');
    return _withShares(
      (shares, _) async {
        final tree = await shares.inspectTree(link, null, CancellationToken());
        expect(tree.files.single.file, (
          name: 'test.pdf',
          id: '0:5',
          bytes: 123,
        ));
        await expectLater(
          shares.resolveResource(
            link,
            tree.files.single.file,
            null,
            CancellationToken(),
          ),
          _problem(PublicationProblem.guestLimit),
        );
      },
      host: 'yun.123pan.com',
      respond: (request) async {
        if (request.uri.path.endsWith('/get')) {
          expect(request.uri.queryParameters['shareKey'], 'abcdefgh');
          return _respond(request, {
            'code': 0,
            'data': {
              'Next': '-1',
              'InfoList': [
                {
                  'Type': 0,
                  'FileId': 5,
                  'FileName': 'test.pdf',
                  'Size': 123,
                  'Etag': 'original-etag',
                  'S3KeyFlag': 'storage',
                },
              ],
            },
          });
        }
        expect(request.uri.path, '/b/api/share/download/info');
        final data = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        expect(data['etag'], 'original-etag');
        expect(data['fileId'], 5);
        return _respond(request, {'code': 5112, 'message': '分享方提取流量包不足'});
      },
    );
  });

  test('123 temporary login is scoped, guest-first and revocable', () {
    final link = Uri.https('www.123pan.cn', '/s/abcdefgh.html');
    final auth = <String?>[];
    final accounts = CloudDriveAccounts();
    return withPublicationCatalogue(
      (_) async {
        final transport = MediaHttpClient();
        try {
          final http = PublicationHttp(transport, authorize: (_) {});
          final shares = PublicationShareResolver(
            http,
            cloudAccounts: accounts,
          );
          await accounts.signIn123(
            http,
            'test',
            'password',
            CancellationToken(),
            () {},
          );
          final item = (name: 'a.pdf', id: '0:5', bytes: 8);
          final result = await shares.resolveResource(
            link,
            item,
            null,
            CancellationToken(),
          );
          expect(result.uri.host, 'cdn.123pan.cn');
          expect(auth, [null, 'Bearer fixture-auth-token']);
          accounts.clear();
          await expectLater(
            shares.resolveResource(link, item, null, CancellationToken()),
            _problem(PublicationProblem.login),
          );
          expect(auth.last, isNull);
          await expectLater(
            accounts.signIn123(
              http,
              'test',
              'password',
              CancellationToken()..cancel(),
              () {},
            ),
            throwsA(isA<RequestCancelled>()),
          );
          expect(accounts.pan123, isNull);
        } finally {
          transport.close();
        }
      },
      host: 'yun.123pan.com',
      extraHosts: {'user.123pan.cn'},
      respond: (request) async {
        final value = request.headers.value('authorization');
        if (request.uri.path == '/api/user/sign_in') {
          expect(value, isNull);
          expect(request.headers.value('origin'), 'https://user.123pan.cn');
          expect(request.headers.value('app-version'), '132');
          expect(
            request.headers.value('loginuuid'),
            matches(RegExp(r'^[0-9a-f]{32}$')),
          );
          return _respond(request, {
            'code': 200,
            'data': {'token': 'fixture-auth-token'},
          });
        }
        if (request.uri.path.endsWith('/get')) {
          expect(value, isNull);
          return _respond(request, {
            'code': 0,
            'data': {
              'Next': '-1',
              'InfoList': [
                {
                  'Type': 0,
                  'FileId': 5,
                  'FileName': 'a.pdf',
                  'Size': 8,
                  'Etag': 'tag',
                  'S3KeyFlag': 'key',
                },
              ],
            },
          });
        }
        auth.add(value);
        if (value == null) return _respond(request, {'code': 401}, status: 401);
        return _respond(request, {
          'code': 0,
          'data': {'DownloadURL': 'https://cdn.123pan.cn/document'},
        });
      },
    );
  });
}

void _sessionAndBatchTests() {
  test(
    'UC keeps the guest ticket from the listing without using a configured account',
    () {
      return _withShares(
        (shares, accounts) async {
          accounts.useUc('__pus=example; __puus=fixture');
          final file = await shares.resolveResource(
            Uri.https('drive.uc.cn', '/s/example'),
            (name: 'a.pdf', id: '0:f1', bytes: 8),
            null,
            CancellationToken(),
          );
          expect(file.guest!.forAddress(file.uri), '__pugs=guest');
        },
        host: 'pc-api.uc.cn',
        respond: (request) async {
          Future<void> ok(Object data) =>
              _respond(request, {'data': data, 'status': 200, 'code': 0});
          final cookie = request.headers.value('cookie');
          switch (request.uri.pathSegments.last) {
            case 'token':
              expect(cookie, isNull);
              request.response.cookies.add(
                Cookie('__pugs', 'guest')
                  ..domain = 'uc.cn'
                  ..path = '/'
                  ..secure = true,
              );
              return ok({'stoken': 'guest'});
            case 'detail':
              expect(cookie, '__pugs=guest');
              return ok({
                'list': [
                  {
                    'fid': 'f1',
                    'file_name': 'a.pdf',
                    'size': 8,
                    'dir': false,
                    'share_fid_token': 'share-file',
                  },
                ],
              });
            case 'download':
              expect(cookie, '__pugs=guest');
              return ok([
                {
                  'fid': 'f1',
                  'download_url': 'https://dl-uf-zb.pds.uc.cn/download',
                },
              ]);
            default:
              throw StateError('Unexpected UC request');
          }
        },
      );
    },
  );

  test(
    'UC uses a scoped session only after guest refusal, never on the listing',
    () {
      final link = Uri.https('drive.uc.cn', '/s/example');
      final attempts = <String?>[];
      return _withShares(
        (shares, accounts) async {
          accounts.useUc('__pus=example; __puus=fixture; other=private');
          final result = await shares.resolveResource(
            link,
            (name: 'a.pdf', id: '0:f1', bytes: 8),
            null,
            CancellationToken(),
          );
          expect(attempts, [null, '__pus=example; __puus=fixture']);
          expect(result.guest!.forAddress(result.uri), attempts.last);
          expect(
            result.guest!.forAddress(Uri.https('drive.uc.cn', '/')),
            isNull,
          );
          expect(
            () => accounts.uc!.forOrigin(Uri.https('drive-pc.quark.cn', '/')),
            _problem(PublicationProblem.unsupported),
          );
          expect(
            () => accounts.useUc('__puus=incomplete'),
            throwsFormatException,
          );
          accounts.clear();
          expect(accounts.uc, isNull);
          expect(result.guest!.forAddress(result.uri), isNull);
          expect(
            () => result.scope!(result.uri),
            _problem(PublicationProblem.login),
          );
        },
        host: 'pc-api.uc.cn',
        respond: (request) async {
          final cookie = request.headers.value('cookie');
          Future<void> ok(Object data) =>
              _respond(request, {'data': data, 'status': 200, 'code': 0});
          switch (request.uri.pathSegments.last) {
            case 'token':
              expect(cookie, isNull);
              return ok({'stoken': 'guest'});
            case 'detail':
              expect(cookie, isNull);
              return ok({
                'list': [
                  {
                    'fid': 'f1',
                    'file_name': 'a.pdf',
                    'size': 8,
                    'dir': false,
                    'share_fid_token': 'share-file',
                  },
                ],
              });
            case 'download':
              attempts.add(cookie);
              if (cookie == null) {
                return _respond(request, {'code': 31001}, status: 401);
              }
              return ok([
                {
                  'fid': 'f1',
                  'download_url': 'https://dl-uf-zb.pds.uc.cn/download',
                },
              ]);
            default:
              throw StateError('Unexpected UC request');
          }
        },
      );
    },
  );

  test(
    'a batch resumes at the refused file in the same destination after login',
    () async {
      final directory = await Directory.systemTemp.createTemp('cloud-login-');
      addTearDown(() => directory.delete(recursive: true));
      final previous = FileSelectorPlatform.instance;
      final picker = _Picker(directory.path);
      FileSelectorPlatform.instance = picker;
      addTearDown(() => FileSelectorPlatform.instance = previous);
      final accounts = CloudDriveAccounts();
      final link = Uri.parse('https://yun.139.com/shareweb/#/w/i/abcdefgh');
      final files = <String>[];
      var logins = 0;
      await withPublicationCatalogue(
        (_) async {
          final network = MediaHttpClient();
          addTearDown(network.close);
          final shares = PublicationShareResolver(
            PublicationHttp(network, authorize: (_) {}),
            cloudAccounts: accounts,
          );
          final listing = await shares.inspectTree(
            link,
            null,
            CancellationToken(),
          );
          final result = await CloudResourceDownload(shares, (_) {}).saveBatch(
            link,
            null,
            listing.files,
            (_) {},
            login: (problem) async {
              expect(problem, PublicationProblem.login);
              logins++;
              accounts.useMobile(
                '13000000000',
                'Basic c2FtcGxlLWF1dGhvcml6YXRpb24=',
              );
              return true;
            },
          );
          expect(result!.failure, isNull);
          expect(result.savedPaths, hasLength(2));
          expect(picker.calls, 1);
          expect(logins, 1);
          expect(files, ['/first', '/second']);
          for (final path in result.savedPaths) {
            expect(await File(path).readAsString(), 'data');
          }
        },
        host: 'share-kd-njs.yun.139.com',
        extraHosts: {'cdn.yun.139.com'},
        respond: (request) async {
          final last = request.uri.pathSegments.last;
          if (last != 'dlFromOutLinkV3') {
            expect(request.headers.value('authorization'), isNull);
          }
          switch (last) {
            case 'getOutLinkInfoV6':
              return _respond(request, {
                'resultCode': '0',
                'data': {
                  'nodNum': 2,
                  'coLst': [
                    {
                      'coID': 'a',
                      'coName': 'first.txt',
                      'coSize': 4,
                      'cdnDownLoadUrl': 'https://cdn.yun.139.com/first',
                    },
                    {'coID': 'b', 'coName': 'second.txt', 'coSize': 4},
                  ],
                },
              });
            case 'getContentInfoFromOutLink':
              return _respond(request, {'resultCode': '200000401'});
            case 'dlFromOutLinkV3':
              expect(request.headers.value('authorization'), isNotNull);
              return _respond(request, {
                'resultCode': '0',
                'data': {
                  'extInfo': {
                    'cdnDownloadUrl': 'https://cdn.yun.139.com/second',
                  },
                },
              });
            default:
              files.add(request.uri.path);
              request.response
                ..contentLength = 4
                ..write('data');
              await request.response.close();
          }
        },
      );
    },
  );

  test('Baidu access tokens are replaceable and cleared with the session', () {
    final accounts = CloudDriveAccounts();
    expect(accounts.baiduToken, isNull);
    accounts.useBaiduToken('fixture-baidu-authorized-token');
    expect(accounts.baiduToken, 'fixture-baidu-authorized-token');
    expect(
      () => accounts.useBaiduToken('invalid token'),
      throwsFormatException,
    );
    expect(accounts.baiduToken, 'fixture-baidu-authorized-token');
    accounts.useBaiduToken('fixture-baidu-replacement-token');
    expect(accounts.baiduToken, 'fixture-baidu-replacement-token');
    accounts.clear();
    expect(accounts.baiduToken, isNull);
  });
}

Future<void> _withShares(
  Future<void> Function(PublicationShareResolver, CloudDriveAccounts) run, {
  required String host,
  required Future<void> Function(HttpRequest) respond,
}) => withPublicationCatalogue(
  (_) async {
    final transport = MediaHttpClient();
    try {
      final http = PublicationHttp(transport, authorize: (_) {});
      final accounts = CloudDriveAccounts();
      await run(
        PublicationShareResolver(http, cloudAccounts: accounts),
        accounts,
      );
    } finally {
      transport.close();
    }
  },
  host: host,
  respond: respond,
);

Future<void> _respond(HttpRequest request, Map body, {int status = 200}) async {
  request.response
    ..statusCode = status
    ..headers.contentType = ContentType.json
    ..write(jsonEncode(body));
  await request.response.close();
}

Matcher _problem(PublicationProblem value) => throwsA(
  isA<PublicationFailure>().having((error) => error.problem, 'problem', value),
);

final class _Picker extends FileSelectorPlatform {
  _Picker(this.path);
  final String path;
  int calls = 0;
  @override
  Future<String?> getDirectoryPath({
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    calls++;
    return path;
  }
}

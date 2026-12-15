import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/publications/data/publication_http.dart';
import 'package:zero_player/features/publications/data/publication_prelogin.dart';
import 'package:zero_player/features/publications/data/publication_share.dart';
import 'package:zero_player/features/publications/data/publication_store.dart';
import 'package:zero_player/features/publications/data/publication_zlibrary_catalogue.dart';
import 'package:zero_player/features/publications/data/website_prelogin.dart';
import 'package:zero_player/features/publications/domain/acquisition_task.dart';
import 'package:zero_player/features/publications/domain/publication.dart';

import '../../test_support/local_book_fixtures.dart';
import '../../test_support/publication_catalogue_fixture.dart';

const _username = 'fixture-reader';
const _password = 'fixture-password';
const _site = 'catalogue.fixture.example';
final _origin = Uri.https(_site, '/');
const _form = '''
<form method="post" action="/login">
  <input type="hidden" name="csrf" value="state">
  <input name="user" autocomplete="username" required>
  <input name="pass" type="password" autocomplete="current-password">
  <button>登录</button>
</form>
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const windowsOnly = 'Exercises the Windows account-bound encrypted store';

  test(
    'saved website password signs in after a redirect and retries the task',
    () async {
      var submissions = 0;
      await _withSite(
        (fixture) async {
          final root = await Directory.systemTemp.createTemp('prelogin-test-');
          final services = AppServices.scoped(root, AppDatabase.memory());
          try {
            await services.supervision.load();
            await services.settings.load();
            final module = services.publications;
            final profileUrl = _origin.resolve('/login').toString();
            await module.prelogin.save(
              PreloginSite.website,
              profileUrl,
              _username,
              _password,
            );
            final persisted = await module.store.preference(
              'prelogin_credentials_v1',
            );
            expect(persisted, isNotEmpty);
            expect(
              utf8.decode(base64Decode(persisted!), allowMalformed: true),
              isNot(contains(_password)),
            );
            final reopened = PublicationPrelogin(
              module.store,
              module.shares.http,
              (_) {},
            );
            expect((await reopened.profiles()).single.username, _username);
            expect(fixture.requests, isEmpty);

            Future<AcquisitionTask> download(String id) async {
              final edition = PublicationEdition(
                id: publicationId(id),
                title: 'Prelogin PDF $id',
                candidates: [
                  AcquisitionCandidate(
                    source: 'manual',
                    link: _origin.resolve('/$id.pdf'),
                    format: PublicationFormat.pdf,
                  ),
                ],
              );
              final taskId = await module.workflow.add(
                edition,
                PublicationFormat.pdf,
              );
              return _waitTask(module.store, taskId);
            }

            expect(
              (await download('first')).state,
              AcquisitionState.downloaded,
            );
            expect(
              (await download('second')).state,
              AcquisitionState.downloaded,
            );
            expect(submissions, 1);
            await module.prelogin.remove(
              (await module.prelogin.profiles()).single,
            );
            expect((await download('third')).state, AcquisitionState.failed);
            expect(submissions, 1);
            expect(await module.prelogin.profiles(), isEmpty);
          } finally {
            await services.close();
            await root.delete(recursive: true);
          }
        },
        host: _site,
        respond: (request) async {
          final response = request.response;
          if (request.uri.path == '/login') {
            if (request.method == 'POST') {
              submissions++;
              final fields = Uri.splitQueryString(
                await utf8.decoder.bind(request).join(),
              );
              expect(fields, {
                'user': _username,
                'pass': _password,
                'csrf': 'state',
              });
              response.cookies.add(Cookie('account', 'verified')..path = '/');
              response.statusCode = HttpStatus.seeOther;
              response.headers.set('location', '/');
            } else {
              _html(response, _form);
            }
          } else if (request.cookies.any(
            (cookie) => cookie.value == 'verified',
          )) {
            final pdf = samplePdf();
            response.headers.contentType = ContentType('application', 'pdf');
            response.contentLength = pdf.length;
            response.add(pdf);
          } else {
            response.statusCode = HttpStatus.found;
            response.headers.set('location', '/login');
          }
          await response.close();
        },
      );
    },
    skip: Platform.isWindows ? false : windowsOnly,
  );

  test(
    'a cross-origin or CAPTCHA form gets no automatic submission',
    () async {
      for (final markup in [
        _form.replaceFirst(
          'action="/login"',
          'action="https://external.example/login"',
        ),
        _form.replaceFirst(
          '<button>',
          '<img src="/captcha.png" alt="验证码"><button>',
        ),
      ]) {
        await _withSite(
          (fixture) => _withAccounts((accounts, _) async {
            await accounts.save(
              PreloginSite.website,
              _origin.resolve('/login').toString(),
              _username,
              _password,
            );
            final prelogin = WebsitePrelogin(accounts);
            await expectLater(
              prelogin.signIn(_origin, CancellationToken()),
              _failure(PublicationProblem.challenge),
            );
            expect(fixture.requests.map((uri) => uri.path), ['/login']);
          }),
          host: _site,
          respond: (request) async {
            expect(request.method, 'GET');
            _html(request.response, markup);
            await request.response.close();
          },
        );
      }
    },
    skip: Platform.isWindows ? false : windowsOnly,
  );

  test(
    '123 account login is tried on demand and the token stays on its API',
    () async {
      const token = 'fixture-bearer-token';
      var expire = false;
      var logins = 0;
      await _withSite(
        (_) => _withAccounts((accounts, http) async {
          await accounts.save(PreloginSite.pan123, '', _username, _password);
          final shares = PublicationShareResolver(http, prelogin: accounts);
          final link = Uri.https('www.123pan.com', '/s/abcdefgh.html');
          const file = (name: 'a.pdf', id: '0:5', bytes: 3);
          final cancellation = CancellationToken();
          final result = await shares.resolveResource(
            link,
            file,
            null,
            cancellation,
          );
          final response = await http.openDownload(result, cancellation);
          expect(await utf8.decoder.bind(response.body).join(), 'PDF');
          expect(logins, 1);
          expire = true;
          await shares.resolveResource(link, file, null, cancellation);
          expect(logins, 2);
        }),
        host: 'yun.123pan.com',
        extraHosts: const {'user.123pan.cn', 'fixture.123pan.com'},
        respond: (request) async {
          final response = request.response;
          switch (request.uri.path) {
            case '/b/api/share/get':
              expect(request.headers.value('authorization'), isNull);
              _json(response, {
                'code': 0,
                'data': {
                  'Next': '-1',
                  'InfoList': [
                    {
                      'Type': 0,
                      'FileId': 5,
                      'FileName': 'a.pdf',
                      'Size': 3,
                      'Etag': 'etag',
                      'S3KeyFlag': 's3',
                    },
                  ],
                },
              });
            case '/b/api/share/download/info':
              if ((!expire || logins > 1) &&
                  request.headers.value('authorization') == 'Bearer $token') {
                _json(response, {
                  'code': 0,
                  'data': {'DownloadURL': 'https://fixture.123pan.com/file'},
                });
              } else {
                response.statusCode = HttpStatus.unauthorized;
                _json(response, {'code': 401, 'message': '请登录'});
              }
            case '/api/user/sign_in':
              logins++;
              expect(request.headers.value('authorization'), isNull);
              expect(jsonDecode(await utf8.decoder.bind(request).join()), {
                'remember': false,
                'passport': _username,
                'password': _password,
              });
              _json(response, {
                'code': 200,
                'data': {'token': token},
              });
            case '/file':
              expect(request.headers.value('authorization'), isNull);
              response.write('PDF');
          }
          await response.close();
        },
      );
    },
    skip: Platform.isWindows ? false : windowsOnly,
  );

  test(
    'Z-Library downloads retry once with the saved login session',
    () async {
      await _withSite(
        (fixture) => _withAccounts((accounts, http) async {
          await accounts.save(
            PreloginSite.zlibraryBy,
            '',
            _username,
            _password,
          );
          final catalogue = ZlibraryCatalogue.by(http)..prelogin = accounts;
          final book = Uri.https('zh.z101.by', '/book/123/aabbcc');
          final result = await catalogue.download(
            AcquisitionCandidate(
              source: zlibraryBySource,
              link: book,
              page: book,
              format: PublicationFormat.pdf,
            ),
            CancellationToken(),
          );
          expect(result.uri.host, 'download.example');
          expect(fixture.requests.map((uri) => uri.path), [
            '/eapi/user/login',
            '/eapi/book/123/aabbcc/file',
          ]);
        }),
        host: 'zh.z101.by',
        respond: (request) async {
          final response = request.response;
          if (request.uri.path == '/eapi/user/login') {
            expect(
              Uri.splitQueryString(await utf8.decoder.bind(request).join()),
              {'email': _username, 'password': _password},
            );
            _json(response, {
              'success': 1,
              'user': {'id': 7, 'remix_userkey': 'fixture-key'},
            });
          } else {
            expect(
              request.cookies.map((cookie) => cookie.name),
              contains('remix_userkey'),
            );
            _json(response, {
              'success': 1,
              'file': {
                'extension': 'pdf',
                'downloadLink': 'https://download.example/book.pdf',
              },
            });
          }
          await response.close();
        },
      );
    },
    skip: Platform.isWindows ? false : windowsOnly,
  );
}

Future<AcquisitionTask> _waitTask(PublicationStore store, String id) async {
  final watch = Stopwatch()..start();
  AcquisitionTask? task;
  while (watch.elapsed < const Duration(seconds: 10)) {
    task = await store.task(id);
    if (task?.state == AcquisitionState.downloaded ||
        task?.state == AcquisitionState.failed) {
      return task!;
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('Task did not finish: ${task?.state.name}, ${task?.problem?.name}');
}

Future<void> _withAccounts(
  Future<void> Function(PublicationPrelogin, PublicationHttp) run,
) async {
  final db = AppDatabase.memory();
  final transport = MediaHttpClient();
  try {
    final http = PublicationHttp(transport, authorize: (_) {});
    final accounts = PublicationPrelogin(PublicationStore(db), http, (_) {});
    await run(accounts, http);
  } finally {
    transport.close();
    await db.close();
  }
}

final class _RealHttp extends HttpOverrides {}

Future<void> _withSite(
  Future<void> Function(PublicationCatalogueFixture) run, {
  required String host,
  Set<String> extraHosts = const {},
  required Future<void> Function(HttpRequest) respond,
}) => HttpOverrides.runZoned(
  () => withPublicationCatalogue(
    run,
    host: host,
    extraHosts: extraHosts,
    respond: respond,
  ),
  createHttpClient: _RealHttp().createHttpClient,
);

Matcher _failure(PublicationProblem problem) => throwsA(
  isA<PublicationFailure>().having(
    (error) => error.problem,
    'problem',
    problem,
  ),
);

void _html(HttpResponse response, String text) {
  response.headers.contentType = ContentType.html;
  response.write(text);
}

void _json(HttpResponse response, Object data) {
  response.headers.contentType = ContentType.json;
  response.write(jsonEncode(data));
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/publications/data/publication_http.dart';
import 'package:zero_player/features/publications/data/publication_sources.dart';
import 'package:zero_player/features/publications/data/publication_zlibrary_catalogue.dart';
import 'package:zero_player/features/publications/domain/publication.dart';

import '../../test_support/publication_catalogue_fixture.dart';

const _book = {
  'id': 123,
  'hash': 'aabbcc',
  'title': '样本书',
  'author': '作者',
  'extension': 'EPUB',
  'identifier': '9780140449136, 0140449132',
  'cover': 'https://covers.z-libcdn.com/book.jpg',
};

Matcher _problem(PublicationProblem problem) => isA<PublicationFailure>()
    .having((error) => error.problem, 'problem', problem);

void main() {
  test(
    'live-shaped popular rows use the published page and ISBN safely',
    () async {
      await withPublicationCatalogue(
        (_) async {
          final transport = MediaHttpClient();
          try {
            final catalogue = ZlibraryCatalogue.by(
              PublicationHttp(transport, authorize: (_) {}),
            );
            final rows = await catalogue.search(
              '',
              CancellationToken(),
              maxPages: 1,
              allowed: (_) => true,
            );
            expect(rows.first.page?.pathSegments, [
              'book',
              'public-id',
              '书目.html',
            ]);
            expect(rows.first.isbn, '9780140449136');
            expect(rows.first.cover?.host, 's3proxy-alp2-covers.cdn-zlib.sk');
            expect(rows.first.candidates, isEmpty);
            expect(rows.last.page?.host, 'zh.z101.by');
            expect(rows.last.cover, isNull);
          } finally {
            transport.close();
          }
        },
        host: 'zh.z101.by',
        respond: (request) async {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'success': 1,
              'books': [
                {
                  'title': '书目',
                  'id': 123,
                  'hash': 'aabbcc',
                  'isbn': '9780140449136',
                  'url': '/book/public-id/书目.html',
                  'cover':
                      'https://s3proxy-alp2-covers.cdn-zlib.sk/covers/book.jpg',
                },
                {
                  'title': '外部地址',
                  'id': 124,
                  'hash': 'bbccdd',
                  'url': 'https://outside.example/book/bad',
                  'cover': 'https://outside.example/book.jpg',
                },
              ],
            }),
          );
          await request.response.close();
        },
      );
    },
  );

  test(
    'search distinguishes localized refusal, login and browser verification',
    () async {
      await withPublicationCatalogue(
        (fixture) async {
          final transport = MediaHttpClient();
          try {
            final http = PublicationHttp(transport, authorize: (_) {});
            final by = ZlibraryCatalogue.by(http);
            final sk = ZlibraryCatalogue.sk(http);
            Future<List<PublicationEdition>> search(
              ZlibraryCatalogue site,
              String query,
            ) => site.search(
              query,
              CancellationToken(),
              maxPages: 1,
              allowed: (_) => true,
            );
            await expectLater(
              search(by, 'denied'),
              throwsA(_problem(PublicationProblem.sourceDenied)),
            );
            await expectLater(
              search(by, 'signin'),
              throwsA(_problem(PublicationProblem.login)),
            );
            await expectLater(
              search(sk, 'verify'),
              throwsA(_problem(PublicationProblem.challenge)),
            );
            expect(fixture.requests, hasLength(3));
            final website = zlibraryWebsiteSearch(zlibrarySkHome, '测试 / ?');
            expect(website.host, zlibrarySkHome.host);
            expect(website.pathSegments, ['s', '测试 / ?']);
            expect(website.hasQuery, isFalse);
          } finally {
            transport.close();
          }
        },
        host: 'zh.z101.by',
        extraHosts: {'zh.z-library.sk'},
        respond: (request) async {
          final form = Uri.splitQueryString(
            await utf8.decoder.bind(request).join(),
          );
          final response = request.response;
          switch (form['message']) {
            case 'verify':
              response
                ..statusCode = 307
                ..headers.set(
                  'location',
                  'https://zh.z-library.sk/eapi/book/search',
                );
            case 'signin':
              response
                ..statusCode = 403
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'success': 0, 'error': '登录到您的账户'}));
            default:
              response
                ..statusCode = 400
                ..headers.contentType = ContentType.json
                ..write(jsonEncode({'success': 0, 'error': '拒绝访问'}));
          }
          await response.close();
        },
      );
    },
  );

  test('both built-in channels have distinct catalogue identities', () {
    final transport = MediaHttpClient();
    addTearDown(transport.close);
    final http = PublicationHttp(transport, authorize: (_) {});
    final sites = builtinPublicationSources
        .where((source) => isZlibrarySource(source.id))
        .toList();
    expect(sites.map((source) => source.website), [
      zlibraryByHome,
      zlibrarySkHome,
    ]);
    expect(sites.every((source) => source.enabledByDefault), isTrue);
    expect(
      sites.map(
        (source) => (source.catalogue!(http) as ZlibraryCatalogue).origin.host,
      ),
      ['zh.z101.by', 'zh.z-library.sk'],
    );
  });

  test(
    'search, login and file resolution keep each channel session private',
    () async {
      final calls = <({String path, String? cookie, String body})>[];
      var expired = false;
      await withPublicationCatalogue(
        (fixture) async {
          final transport = MediaHttpClient();
          try {
            final http = PublicationHttp(transport, authorize: (_) {});
            final by = ZlibraryCatalogue.by(http);
            final sk = ZlibraryCatalogue.sk(http);
            final token = CancellationToken();
            await by.check(token);
            final books = await by.search(
              '样本书',
              token,
              maxPages: 3,
              allowed: (_) => true,
              filter: PublicationFieldSearch(
                PublicationSearchField.isbn,
                '0140449132',
              ),
            );
            expect(books.single.title, '样本书');
            expect(books.single.cover?.host, 'covers.z-libcdn.com');
            final candidate = books.single.candidates.single;
            expect(candidate.format, PublicationFormat.epub);
            expect(calls.last.body, contains('page=1'));
            expect(fixture.requests.last.host, by.origin.host);
            await expectLater(
              by.download(candidate, token),
              throwsA(_problem(PublicationProblem.login)),
            );
            await by.signIn('reader@example.org', 'test password', token);
            expect(Uri.splitQueryString(calls.last.body), {
              'email': 'reader@example.org',
              'password': 'test password',
            });
            expect(by.signedIn, isTrue);
            expect(sk.signedIn, isFalse);
            await sk.search('样本书', token, maxPages: 1, allowed: (_) => true);
            expect(fixture.requests.last.host, sk.origin.host);
            expect(calls.last.cookie, isNull);
            await expectLater(
              sk.download(candidate, token),
              throwsA(_problem(PublicationProblem.unsupported)),
            );
            final download = await by.download(candidate, token);
            expect(calls.last.cookie, contains('remix_userid=42'));
            expect(calls.last.cookie, contains('remix_userkey=test_session'));
            expect(download.uri.host, 'download.example.org');
            expect(download.guest, isNull);
            expect(download.uri.toString(), isNot(candidate.link.toString()));
            expired = true;
            await expectLater(
              by.download(candidate, token),
              throwsA(_problem(PublicationProblem.login)),
            );
            expect(by.signedIn, isFalse);
            expect(
              () => download.scope!(download.uri),
              throwsA(_problem(PublicationProblem.login)),
            );
          } finally {
            transport.close();
          }
        },
        host: 'zh.z101.by',
        extraHosts: {'zh.z-library.sk'},
        respond: (request) async {
          final path = request.uri.path;
          final body = await utf8.decoder.bind(request).join();
          calls.add((
            path: path,
            cookie: request.headers.value('cookie'),
            body: body,
          ));
          final response = switch (path) {
            '/eapi/user/login' => {
              'success': 1,
              'user': {'id': 42, 'remix_userkey': 'test_session'},
            },
            '/eapi/book/123/aabbcc/file' when expired => {
              'success': 0,
              'error': 'Please login',
            },
            '/eapi/book/123/aabbcc/file' => {
              'success': 1,
              'file': {
                'extension': 'epub',
                'downloadLink':
                    'https://download.example.org/book.epub?signature=temporary',
              },
            },
            _ => {
              'success': 1,
              'books': [_book],
            },
          };
          request.response.headers.contentType = ContentType.json;
          request.response.write(jsonEncode(response));
          await request.response.close();
        },
      );
    },
  );

  test('login never replays credentials to a redirect destination', () async {
    await withPublicationCatalogue(
      (fixture) async {
        final transport = MediaHttpClient();
        try {
          final catalogue = ZlibraryCatalogue.sk(
            PublicationHttp(transport, authorize: (_) {}),
          );
          await expectLater(
            catalogue.signIn(
              'reader@example.org',
              'test password',
              CancellationToken(),
            ),
            throwsA(_problem(PublicationProblem.challenge)),
          );
          expect(fixture.requests.single.path, '/eapi/user/login');
          expect(catalogue.signedIn, isFalse);
        } finally {
          transport.close();
        }
      },
      host: 'zh.z-library.sk',
      extraHosts: {'offsite.example.org'},
      respond: (request) async {
        await request.drain<void>();
        request.response
          ..statusCode = HttpStatus.temporaryRedirect
          ..headers.set('location', 'https://offsite.example.org/login');
        await request.response.close();
      },
    );
  });
}

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/network/network_target_policy.dart';
import 'package:zero_player/features/books/data/book_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_search_session.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';

import '../../test_support/publication_catalogue_fixture.dart';

void main() {
  late List<Map> rows;
  setUpAll(() async {
    final bytes = await File(
      'assets/catalogs/books/legado/catalog.json.bz2',
    ).readAsBytes();
    rows =
        (jsonDecode(utf8.decode(BZip2Decoder().decodeBytes(bytes)))['records']
                as List)
            .cast<Map>();
  });
  test(
    'archived static search forms round-trip with duplicates and special characters',
    () {
      final source = parseBookSourceRecord({
        'bookSourceName': '解析回放',
        'bookSourceUrl': 'https://books.example/',
        'searchUrl': '/find?q={{key}}',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleContent': {'content': 'p@text'},
      });
      const keyword = '书+春&x=2';
      var checked = 0, repeated = 0;
      for (final row in rows) {
        if (!const {
          '0',
          'text',
          '',
        }.contains((row['bookSourceType'] ?? '0').toString())) {
          continue;
        }
        final url = row['searchUrl'];
        if (url is! String || !url.contains(',') || !url.contains('{{key}}')) {
          continue;
        }
        Object? data;
        try {
          data = jsonDecode(url.substring(url.indexOf(',') + 1));
        } on FormatException {
          continue;
        }
        if (data is! Map || '${data['method']}'.toUpperCase() != 'POST') {
          continue;
        }
        final body = data['body'];
        if (body is! String ||
            !body.contains('{{key}}') ||
            body.trimLeft().startsWith('{') ||
            body
                .replaceAll('{{key}}', '')
                .replaceAll('{{page}}', '')
                .contains('{{')) {
          continue;
        }
        // Only replay the form and codec. Never execute archive scripts or
        // contact a site, and never copy its headers to the fixture.
        final rule =
            '/find,${jsonEncode({'method': 'POST', 'charset': data['charset'], 'body': body})}';
        final request = LegadoRequest.parse(
          source,
          source.endpoint,
          rule,
          key: keyword,
          page: 3,
        );
        final fields = request.formFields!;
        expect(
          fields,
          hasLength(body.split('&').where((s) => s.isNotEmpty).length),
        );
        expect(fields.any((p) => p.$2?.contains(keyword) == true), isTrue);
        final stored = LegadoRequest.parse(
          source,
          source.endpoint,
          request.reference,
        );
        expect(stored.formFields, fields);
        expect(stored.targetKey, request.targetKey);
        if (fields.length != request.form!.length) repeated++;
        checked++;
      }
      expect(checked, greaterThanOrEqualTo(838));
      expect(repeated, greaterThanOrEqualTo(8));
    },
  );

  test(
    'bundled fixed search and relative book links run against isolated fixture responses',
    () async {
      const address =
          'https://so.biqusoso.com/s.php?ie=utf-8&siteid=qu-la.com&q={{key}}';
      final row = rows.firstWhere(
        (r) =>
            r['searchUrl'] == address &&
            r['bookSourceUrl'] == 'https://www.qu-la.com/',
      );
      final data = jsonEncode([row]);
      expect(parseBookSources(data).rejected, 1);
      final staged = await parseBookSourcesOffThread(
        data,
        stageSearchSites: true,
      );
      final source = staged.sources.single;
      expect(source.needsSearchReview, isTrue);
      expect(source.declaredLegadoSearch!.host, 'so.biqusoso.com');
      expect(
        parseBookSourceBytes(
          utf8.encode(data),
          stageSearchSites: true,
        ).sources.single.id,
        source.id,
      );
      await withPublicationCatalogue(
        (fixture) async {
          final http = MediaHttpClient();
          try {
            final client = BookClient(DocumentClient(http));
            final token = CancellationToken();
            await expectLater(
              client.books(source, '测试', token),
              throwsFormatException,
            );
            expect(fixture.requests, isEmpty);
            final found = await client.books(
              source,
              '春&秋',
              token,
              authorizeScriptSearch: (site) {
                expect(site.endpoint.host, 'so.biqusoso.com');
              },
            );
            expect(found.single.title, '春秋');
            expect(found.single.author, '作者甲');
            expect(found.single.uri, Uri.parse('https://www.qu-la.com/book/1'));
            final chapters = await client.chapters(source, found.single, token);
            expect(chapters.map((c) => c.title), ['第一章', '第二章']);
            expect(
              await client.text(
                source,
                chapters.last,
                token,
                book: found.single,
              ),
              contains('第二章正文'),
            );
            expect(fixture.requests.first.queryParameters, {
              'ie': 'utf-8',
              'siteid': 'qu-la.com',
              'q': '春&秋',
            });
            expect(fixture.requests.map((r) => r.host), [
              'so.biqusoso.com',
              'www.qu-la.com',
              'www.qu-la.com',
            ]);
          } finally {
            http.close();
          }
        },
        host: 'www.qu-la.com',
        extraHosts: {'so.biqusoso.com'},
        respond: (req) async {
          req.response.headers.contentType = ContentType.html;
          req.response.write(switch (req.uri.path) {
            '/s.php' =>
              '<ul class="search-list"><li>表头</li><li><span class="s2"><a href="/book/1">春秋</a></span><b class="s4">作者甲</b></li></ul>',
            '/book/1' =>
              '<div class="book-chapter-list"><ul><li><a href="/latest">最新</a></li></ul><ul><li><a href="/one">第一章</a></li><li><a href="/two">第二章</a></li></ul></div>',
            '/two' => '<section id="txt">第二章正文<br>下一段</section>',
            _ => '',
          });
          await req.response.close();
        },
      );
    },
  );

  test(
    'GBK search paths keep the approved template and original reading site',
    () async {
      const index = 'vodtwcom.allxiaoshuo.com';
      final row = rows.firstWhere(
        (r) =>
            r['bookSourceUrl'] == 'https://www.vodtw.com' &&
            '${r['searchUrl']}'.startsWith(
              'https://$index/search_{{key}}.html,',
            ),
      );
      final source = parseBookSourceRecord(row, stageSearchSites: true);
      final search = source.legado!.search;
      final session = LegadoSearchSession(source, (_) {});
      final request = session.parse(search, '剑来', 1);
      expect(request.uri.path, '/search_%BD%A3%C0%B4.html');
      void check() => NetworkTargetPolicy.validateUri(
        request.uri,
        legacyQueryEncoding: true,
      );
      expect(check, throwsFormatException);
      for (final invalid in ['../目录', r'章\节', '第\n章', '第%2F章']) {
        expect(() => session.parse(search, invalid, 1), throwsFormatException);
      }
      await expectLater(
        session.load(request, (_) async => fail('helper'), helper: true),
        throwsFormatException,
      );
      await session.load(request, (site) async {
        check();
        expect(
          () => NetworkTargetPolicy.validateUri(
            request.uri.replace(query: 'bad=%0A'),
            legacyQueryEncoding: true,
          ),
          throwsFormatException,
        );
        expect(
          () => NetworkTargetPolicy.validateUri(
            request.uri.replace(path: '/bad_%BD%A3'),
          ),
          throwsFormatException,
        );
        return Document(request.uri, const []);
      }, helper: false);
      expect(check, throwsFormatException);
      await withPublicationCatalogue(
        (fixture) async {
          final http = MediaHttpClient(allowLegacyQueryEncoding: true);
          try {
            final client = BookClient(DocumentClient(http));
            await expectLater(
              client.books(source, '剑来', CancellationToken()),
              throwsFormatException,
            );
            expect(fixture.requests, isEmpty);
            final books = await client.books(
              source,
              '剑来',
              CancellationToken(),
              authorizeScriptSearch: (site) =>
                  expect(site.endpoint.host, index),
            );
            expect(fixture.requests.single, request.uri);
            expect(books.single.title, '剑来');
            expect(books.single.uri, Uri.parse('https://www.vodtw.com/1'));
          } finally {
            http.close();
          }
        },
        host: index,
        respond: (req) async {
          req.response.headers.contentType = ContentType.html;
          req.response.write(
            '<ul><li><a class="h1" href="/1">剑来</a><span class="b1">作者</span></li></ul>',
          );
          await req.response.close();
        },
      );
    },
  );

  test(
    'unmodified book-search template from the bundled QQ rules encodes one safe path segment',
    () {
      final row = rows.firstWhere(
        (r) =>
            r['searchUrl'] ==
                'https://ubook.reader.qq.com/book-search/{{key}}' &&
            r['bookSourceUrl'] == 'https://h5.reader.qq.com',
      );
      final source = parseBookSourceRecord(row, stageSearchSites: true);
      final session = LegadoSearchSession(source, (_) {});
      final req = session.parse(source.legado!.search, '三国 演义', 1);
      expect(req.uri.pathSegments, ['book-search', '三国 演义']);
      expect(req.uri.host, 'ubook.reader.qq.com');
      expect(source.endpoint.host, 'h5.reader.qq.com');
      expect(() => source.requestTarget(req.uri), throwsFormatException);
    },
  );
}

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/data/book_client.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_import.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';
import 'package:zero_player/features/books/data/legado/legado_search_session.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_site_audit_clues.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';

import '../../test_support/publication_catalogue_fixture.dart';

void main() {
  const origin = 'https://fiction.example';
  const index = 'https://lookup.example';
  const reading = 'https://read.example';
  const detail = r'<js>1</js>https://read.example/book/{{result}}/{{$.id}}';
  Map record({
    String link = detail,
    String toc = '$reading/list/{{book.name}}',
    String chapter = 'href',
  }) => {
    'bookSourceUrl': origin,
    'bookSourceName': '三站示例',
    'searchUrl': '$index/query?q={{key}}',
    'header': {'Origin': origin, 'Referer': '$origin/name'},
    'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': link},
    'ruleBookInfo': {'tocUrl': toc},
    'ruleToc': {
      'chapterList': 'a',
      'chapterName': 'text',
      'chapterUrl': chapter,
    },
    'ruleContent': {'content': 'article@text'},
  };
  BookSource stage(Map row) =>
      parseBookSourceRecord(row, stageSearchSites: true);
  test(
    'two literal declarations preserve the source identity and exactly one reading origin',
    () {
      final old = importLegadoBook(record());
      final value = stage(record());
      final source = BookSource.fromJson(
        jsonDecode(jsonEncode(value.toJson())),
      );
      expect(source.id, old.id);
      expect(source.endpoint, Uri.parse('$reading/'));
      expect(source.declaredLegadoSearch, Uri.parse('$index/query'));
      expect(source.legado!.originalHost, 'fiction.example');
      expect(source.legado!.headers, isEmpty);
      expect(source.needsScriptReview, isTrue);
      expect(bookScriptApprovalKey(source), startsWith('reading-site-v1:'));
      expect(bookScriptApprovalKey(source), isNot(bookScriptApprovalKey(old)));
      expect(
        () => parseBookSourceRecord(source.toJson()),
        throwsFormatException,
      );
      expect(
        () => BookSource.fromJson({
          ...source.toJson(),
          'url': 'https://other.example/',
        }),
        throwsFormatException,
      );
      for (final disallowed in [index, origin, 'https://other.example']) {
        expect(
          () => source.resolve(source.endpoint, '$disallowed/1'),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'scripts, substitutions, unrelated and ambiguous addresses cannot select a reading site',
    () {
      for (final row in [
        {...record(), 'searchUrl': '//other.example/query?q={{key}}'},
        record(link: '@js:"$reading/book/1"'),
        record(link: '<js>"$reading/book/1"</js>'),
        record(link: 'https://{{book.kind}}/book'),
        record(link: 'https://read.example:444/file'),
        record(link: 'https://read.example@other.example/file'),
        record(toc: '$origin/toc'),
        record(toc: 'a@href'),
        record(chapter: 'https://other.example/read/1'),
        record(link: '$index/detail/1', toc: '$index/list/1'),
      ]) {
        final source = stage(row);
        expect(source.endpoint.origin, origin);
        expect(source.legado!.separateReading, isFalse);
      }
      expect(
        () => stage(
          record(link: 'https://127.0.0.1/a', toc: 'https://127.0.0.1/b'),
        ),
        throwsFormatException,
      );
    },
  );

  test('a chapter template does not grant general host or media access', () {
    const host = 'https://chapters.example';
    final source = stage(
      record(
        chapter: r'https://chapters.example/text/@get:{bid}/{{$.id}}.html',
      ),
    );
    expect(bookScriptApprovalKey(source), startsWith('chapter-site-v1:'));
    expect(source.legado!.chapterSite!.origin.host, 'chapters.example');
    const good = '$host/text/391/28.html';
    final request = LegadoRequest.chapter(source, good);
    expect(request.reference, isEmpty);
    expect(request.headers, isEmpty);
    expect(() => source.requestTarget(Uri.parse(good)), throwsFormatException);
    expect(
      () => source.requestTarget(Uri.parse(good), media: true),
      throwsFormatException,
    );
    expect(
      () => LegadoRequest.parse(source, source.endpoint, good),
      throwsFormatException,
    );
    for (final link in [
      '$host/text/391/28.html?z=1',
      '$host/text/391/28.html#x',
      '$host/other/391/28.html',
      '$host/text/391/dir/28.html',
      '$host/text/391/%2F.html',
      '$host/text/391/28.html,{"method":"GET"}',
      '$index/text/391/28.html',
    ]) {
      expect(
        () => LegadoRequest.chapter(source, link),
        throwsFormatException,
        reason: link,
      );
    }
    final query = stage(
      record(
        chapter:
            r'http://chapters.example/entry?id={{$.novel}}&no={{$.chapter}}',
      ),
    );
    expect(
      LegadoRequest.chapter(
        query,
        'http://chapters.example/entry?id=2&no=13',
      ).uri.scheme,
      'https',
    );
    expect(
      () => LegadoRequest.chapter(query, '$host/entry?id=2&no=13&more=4'),
      throwsFormatException,
    );
    for (final template in [
      r'https://chapters.example/entry?token={{$.key}}',
      r'https://chapters.example/entry?a={{$.id}}&a=2',
      r'https://chapters.example/html/{{$.id}},{"method":"POST"}',
      r'https://chapters.example/entry/{{java.get("path")}}',
    ]) {
      expect(stage(record(chapter: template)).legado!.chapterSite, isNull);
    }
  });

  test(
    'standalone chapter GET rechecks approval, stored address and redirect boundaries',
    () async {
      const host = 'chapters.example';
      final source = stage(
        record(
          chapter: r'https://chapters.example/text/@get:{bid}/{{$.id}}.html',
        )..['header'] = {'User-Agent': 'book-source-custom'},
      );
      const first = 'https://$host/text/77/1.html';
      final chapter = BookChapter('第一章', Uri.parse(first));
      final book = Book(
        source.id,
        BookKind.text,
        '春秋',
        '甲',
        source.endpoint.resolve('/book/77'),
      );
      var approved = false;
      var redirect = false;
      final forwarded = <String>[];
      await withPublicationCatalogue(
        (fixture) async {
          final http = MediaHttpClient();
          try {
            final token = CancellationToken();
            final client = BookClient(
              DocumentClient(http),
              allowLegadoPage: (_, u) => true,
              allowLegadoChapter: (s, u) =>
                  approved && s.id == source.id && u == chapter.uri,
            );
            Future<String> read(BookChapter item) =>
                client.text(source, item, token, book: book);
            await expectLater(read(chapter), throwsFormatException);
            approved = true;
            await expectLater(
              read(
                BookChapter(
                  '异常',
                  chapter.uri,
                  request: '$first,{"method":"GET"}',
                ),
              ),
              throwsFormatException,
            );
            await expectLater(
              read(BookChapter('异常', chapter.uri.resolve('/wrong'))),
              throwsFormatException,
            );
            expect(fixture.requests, isEmpty);
            expect(await read(chapter), '第一章正文');
            expect(forwarded, isEmpty);
            redirect = true;
            await expectLater(read(chapter), throwsA(isA<Exception>()));
            expect(fixture.requests, [chapter.uri, chapter.uri]);
            approved = false;
            await expectLater(read(chapter), throwsFormatException);
            expect(fixture.requests, hasLength(2));
          } finally {
            http.close();
          }
        },
        host: host,
        respond: (req) async {
          if (req.headers.value(HttpHeaders.userAgentHeader) ==
              'book-source-custom') {
            forwarded.add('agent');
          }
          req.response.headers.contentType = ContentType.html;
          if (redirect) {
            req.response.statusCode = 302;
            req.response.headers.set(
              HttpHeaders.locationHeader,
              'https://$host/text/77/2.html',
            );
          } else {
            req.response.write('<article>第一章正文</article>');
          }
          await req.response.close();
        },
      );
    },
  );

  test(
    'separate chapter sites keep volume headers but reject incomplete downloads',
    () async {
      final source = stage(
        record()
          ..['bookSourceUrl'] = 'https://api.jiaston.com'
          ..['ruleToc'] = {
            'chapterList': r'$.items',
            'chapterName': r'$.title',
            'isVolume': r'$.volume',
            'chapterUrl': r'https://chapter.example/read/{{$.id}}.html',
          },
      );
      expect(bookSourceHasHistoricalAmsiClue(source), isTrue);
      expect(
        source.additionalLegadoHosts,
        containsAll(['api.jiaston.com', 'lookup.example', 'chapter.example']),
      );
      Future<LegadoPage> parse(bool valid) => runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.toc,
          address: 'toc',
          input: jsonEncode({
            'items': [
              {'title': '上卷', 'volume': true},
              {'title': '第一章', 'id': 2},
              {'title': '第二章', if (valid) 'id': 3},
            ],
          }),
        ),
        CancellationToken(),
      );
      final page = await parse(true);
      expect(page.chapters.map((item) => item.volume), ['上卷', '上卷']);
      expect(
        page.chapters.last.uri.toString(),
        'https://chapter.example/read/3.html',
      );
      await expectLater(parse(false), throwsFormatException);
    },
  );

  group('bundled reading sites', () => _catalogueTests(stage));
}

void _catalogueTests(BookSource Function(Map) stage) {
  late List<Map> catalog;
  setUpAll(() async {
    final bytes = await File(
      'assets/catalogs/books/legado/catalog.json.bz2',
    ).readAsBytes();
    catalog =
        (jsonDecode(utf8.decode(BZip2Decoder().decodeBytes(bytes)))['records']
                as List)
            .cast<Map>();
  });
  Map findRule(String source, String link) => catalog.firstWhere(
    (row) =>
        row['bookSourceUrl'] == source &&
        row['ruleSearch'] is Map &&
        (row['ruleSearch']['bookUrl'] as String? ?? '').startsWith(link),
  );

  test(
    'named and URL source keys keep the same public chapter template on reload',
    () {
      for (final id in [
        'https://api.leeyegy.com/',
        'API-1#kd11',
        'https://souxs.leeyegy.com#md-yuan11',
      ]) {
        final row = catalog.firstWhere(
          (r) =>
              r['bookSourceUrl'] == id &&
              r['ruleToc'] is Map &&
              (r['ruleToc']['chapterUrl'] as String? ?? '').startsWith(
                'https://contentxs.pysmei.com/',
              ),
        );
        final source = BookSource.fromJson(stage(row).toJson());
        expect(source.id, importLegadoBook(row).id);
        expect(source.endpoint.host, 'infosxs.pysmei.com');
        if (id.contains('souxs.')) {
          final request = LegadoSearchSession(
            source,
            (_) {},
          ).parse(source.legado!.search, '春秋&夏', 1);
          expect(request.uri.origin, 'https://souxs.leeyegy.com');
          expect(request.uri.path, '/search.aspx');
          expect(request.uri.queryParameters, {
            'key': '春秋&夏',
            'siteid': 'app2',
          });
        }
        expect(
          source.legado!.chapterSite!.accepts(
            Uri.parse(
              'https://contentxs.pysmei.com/BookFiles/Html/2/1123/7.html',
            ),
          ),
          isTrue,
        );
        expect(
          source.legado!.chapterSite!.accepts(
            Uri.parse(
              'https://contentxs.pysmei.com/BookFiles/Html/2/1123/info.html?post=1',
            ),
          ),
          isFalse,
        );
      }
    },
  );

  test(
    'catalogue POST rules retain independent search, detail, directory and chapter bodies',
    () async {
      const host = 'api.97yd.com';
      final row = findRule('https://www.97yd.com/', 'https://$host/info,');
      final source = stage(row);
      expect(source.endpoint.host, host);
      expect(source.id, importLegadoBook(row).id);
      final bodies = <String>[];
      await withPublicationCatalogue(
        (site) async {
          final http = MediaHttpClient();
          try {
            final token = CancellationToken();
            var approved = false;
            final client = BookClient(
              DocumentClient(http),
              allowLegadoPage: (s, u) =>
                  approved && s.id == source.id && u.host == host,
            );
            await expectLater(
              client.books(source, '春秋', token),
              throwsFormatException,
            );
            expect(site.requests, isEmpty);
            final found = await client.books(
              source,
              '春秋',
              token,
              authorizeScriptSearch: (s) =>
                  expect(s.endpoint.host, 'www.97yd.com'),
            );
            final book = Book.fromJson(found.single.toJson());
            expect(book.uri.path, '/info');
            await expectLater(
              client.chapters(source, book, token),
              throwsFormatException,
            );
            expect(site.requests, hasLength(1));
            approved = true;
            final chapters = await client.chapters(source, book, token);
            expect(chapters.map((c) => c.title), ['第一章', '第二章']);
            expect(chapters.first.id, isNot(chapters.last.id));
            final saved = BookChapter.fromJson(chapters.last.toJson());
            expect(
              await client.text(source, saved, token, book: book),
              '第二章正文',
            );
            expect(site.requests.map((u) => u.host), [
              'www.97yd.com',
              host,
              host,
              host,
            ]);
            expect(bodies.map(Uri.splitQueryString), [
              {'keyword': '春秋', 'page': '0'},
              {'bookid': '71', 'type': 'all'},
              {'bookid': '71', 'start': '0'},
              {'bookid': '71', 'chapterid': '8'},
            ]);
            approved = false;
            await expectLater(
              client.text(source, saved, token, book: book),
              throwsFormatException,
            );
            expect(site.requests, hasLength(4));
          } finally {
            http.close();
          }
        },
        host: host,
        extraHosts: {'www.97yd.com'},
        respond: (req) async {
          bodies.add(await utf8.decoder.bind(req).join());
          req.response.headers.contentType = ContentType.json;
          req.response.write(switch (req.uri.path) {
            '/search' => '{"data":[{"bookid":71,"title":"春秋","author":"甲"}]}',
            '/info' => '{"data":{"bookid":71,"title":"春秋","author":"甲"}}',
            '/menu' =>
              '{"data":[{"chaptername":"第一章","chapterid":7},{"chaptername":"第二章","chapterid":8}]}',
            '/reader' => '{"data":"第二章正文"}',
            _ => '{}',
          });
          await req.response.close();
        },
      );
    },
  );

  test(
    'catalogue GET rules keep public search and nested JSON chapter lists separate',
    () async {
      const host = 'minipapi.sfacg.com';
      final row = findRule(
        'https://api.sfacg.com',
        'https://$host/pas/mpapi/novels/',
      );
      final source = stage(row);
      expect(source.id, importLegadoBook(row).id);
      expect(
        source.legado!.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('authorization')),
      );
      final privateHeaders = <String>[];
      await withPublicationCatalogue(
        (site) async {
          final http = MediaHttpClient();
          try {
            final token = CancellationToken();
            final client = BookClient(
              DocumentClient(http),
              allowLegadoPage: (s, u) => s.id == source.id && u.host == host,
            );
            final found = await client.books(
              source,
              '春秋',
              token,
              authorizeScriptSearch: (s) =>
                  expect(s.endpoint.host, 'm.sfacg.com'),
            );
            final book = await client.details(source, found.single, token);
            expect(book.description, '作品介绍');
            final chapters = await client.chapters(source, book, token);
            expect(chapters.single.title, '第一章');
            expect(
              await client.text(source, chapters.single, token, book: book),
              '第一章正文',
            );
            expect(site.requests.map((u) => u.host), [
              'm.sfacg.com',
              host,
              host,
              host,
              host,
            ]);
            expect(privateHeaders, isEmpty);
          } finally {
            http.close();
          }
        },
        host: host,
        extraHosts: {'m.sfacg.com'},
        respond: (req) async {
          for (final name in ['authorization', 'cookie']) {
            if (req.headers[name] != null) privateHeaders.add(name);
          }
          req.response.headers.contentType = ContentType.json;
          req.response.write(switch (req.uri.path) {
            '/API/HTML5.ashx' =>
              '{"Novels":[{"NovelID":71,"NovelName":"春秋","AuthorName":"甲"}]}',
            '/pas/mpapi/novels/71' =>
              '{"data":{"novelId":71,"novelName":"春秋","expand":{"intro":"作品介绍"}}}',
            '/pas/mpapi/novels/71/dirs' =>
              '{"data":{"volumeList":[{"chapterList":[{"title":"第一章","chapId":8}]}]}}',
            '/pas/mpapi/Chaps/8' => '{"data":{"expand":{"content":"第一章正文"}}}',
            _ => '{}',
          });
          await req.response.close();
        },
      );
    },
  );
}

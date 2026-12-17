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
import 'package:zero_player/features/books/domain/book.dart';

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

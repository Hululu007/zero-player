import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/data/book_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_search_session.dart';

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

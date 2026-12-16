import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/data/book_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';
import 'package:zero_player/features/books/domain/book.dart';

import '../../test_support/publication_catalogue_fixture.dart';

BookSource _source({Map? search, Map? toc}) => parseBookSourceRecord({
  'bookSourceName': '分页示例',
  'bookSourceUrl': 'https://catalogue.fixture.example',
  'searchUrl': '/search?q={{key}}&page={{page}}',
  'ruleSearch':
      search ??
      {
        'bookList': '-class.item',
        'name': 'tag.h3.0@tag.a.0@text',
        'bookUrl': 'tag.a.0@href',
      },
  'ruleBookInfo': {'tocUrl': '.catalog@href'},
  'ruleToc':
      toc ??
      {
        'chapterList': '-id.list.0@tag.a',
        'chapterName': 'text',
        'chapterUrl': 'href',
        'nextTocUrl': "@css:#pages .gr:not([href='#'])@href",
      },
  'ruleContent': {
    'content': 'class.con.0@tag.p@text',
    'nextContentUrl': 'class.prenext.0@tag.span.-1@text.下一页.0@href',
    'replaceRegex': r'##尾广告\s+头广告',
  },
});

void main() {
  test('page alternatives do not become URL options', () {
    final source = _source();
    final request = LegadoRequest.parse(
      source,
      source.endpoint,
      '/search<,{{page}}>.html,{"method":"POST","body":"q={{key}}"}',
      key: '一 & 二',
      page: 3,
    );
    expect(request.uri.path, '/search3.html');
    expect(request.form, {'q': '一 & 二'});
  });
  test(
    'search, separate TOC, global reversal and chapter boundaries survive reload',
    () async {
      await withPublicationCatalogue(
        (fixture) async {
          final http = MediaHttpClient();
          try {
            final client = BookClient(DocumentClient(http));
            final source = _source();
            final token = CancellationToken();
            expect(source.hasSearchPages, isTrue);
            final books = await client.books(source, '春 & 秋', token, page: 2);
            expect(fixture.requests.single.queryParameters, {
              'q': '春 & 秋',
              'page': '2',
            });
            expect(books.map((b) => b.title), ['春', '秋']);
            final catalog = await client.chapters(source, books.first, token);
            expect(catalog.map((c) => c.title), ['一', '二', '三']);
            final chapter = BookChapter.fromJson(catalog.first.toJson());
            final body = await client.text(
              source,
              chapter,
              token,
              book: books.first,
            );
            expect(body, '前文\n\n后文');
            expect(fixture.requests.map((u) => u.path), [
              '/search',
              '/book',
              '/toc',
              '/toc2',
              '/1',
              '/1b',
            ]);
          } finally {
            http.close();
          }
        },
        respond: (request) async {
          final response = request.response;
          response.headers.contentType = ContentType.html;
          response.write(switch (request.uri.path) {
            '/search' =>
              '<div class=item><h3><a href="/other">秋</a></h3></div><div class=item><h3><a href="/book">春</a></h3></div>',
            '/book' => '<a class=catalog href="/toc">目录</a>',
            '/toc' =>
              '<div id=list><a href="/3">三</a><a href="/2">二</a></div><nav id=pages><a class=gr href="/toc2">下一页</a></nav>',
            '/toc2' =>
              '<div id=list><a href="/2">二</a><a href="/1">一</a></div>',
            '/1' =>
              '<div class=con><p>前文</p><p>尾广告</p></div><nav class=prenext><span><a href="/1b">下一页</a></span></nav>',
            '/1b' =>
              '<div class=con><p>头广告</p><p>后文</p></div><nav class=prenext><span><a href="/2">下一页</a></span></nav>',
            _ => 'wrong page',
          });
          await response.close();
        },
      );
    },
  );
  test(
    'regex capture rows read original markup and compose relative URLs',
    () async {
      final source = _source(
        search: {
          'bookList': r':<a data-id="(\d+)">([^<]+)</a>',
          'name': r'$2',
          'bookUrl': r'/read/$1',
        },
      );
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.books,
          input: '<a data-id="12">甲</a><a data-id="13">乙</a>',
        ),
        CancellationToken(),
      );
      expect(page.books.map((b) => b.uri.path), ['/read/12', '/read/13']);
      expect(page.books.last.title, '乙');
    },
  );
  test('row variables and exclusion indexes resolve the right book', () async {
    final source = _source(
      search: {
        'bookList': 'li.!0',
        'name': '@put:{"id":"a@data-id"}a@text',
        'bookUrl': '/read/@get:{id}',
      },
    );
    final page = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.books,
        input:
            '<ul><li>标题</li><li><a data-id="7">甲</a></li><li><a data-id="9">乙</a></li></ul>',
      ),
      CancellationToken(),
    );
    expect(page.books.map((b) => b.uri.path), ['/read/7', '/read/9']);
  });
}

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
  test(
    'chapter supplements require review, retain literal URLs and cannot replace missing text',
    () async {
      final original = parseBookSourceRecord({
        'bookSourceName': '作者附言',
        'bookSourceUrl': 'https://catalogue.fixture.example',
        'ruleContent': {
          'content': 'article@text',
          'subContent': '#note@text',
          'contentBatch': '@js:result',
          'replaceRegex': r'##尾广告\s+头广告##',
        },
      });
      final s = BookSource.fromJson(original.toJson());
      expect(s.legado!.rules['subContent'], '#note@text');
      expect(s.needsScriptReview, isTrue);
      expect(s.hasLegadoBatch, isFalse);
      var approved = false;
      await withPublicationCatalogue(
        (site) async {
          final http = MediaHttpClient();
          try {
            final client = BookClient(
              DocumentClient(http),
              allowLegadoPage: (source, uri) =>
                  approved &&
                  source.id == s.id &&
                  uri.origin == s.endpoint.origin,
            );
            Future<String> read(String path) => client.text(
              s,
              BookChapter('第一章', s.endpoint.resolve(path)),
              CancellationToken(),
            );
            await expectLater(read('/chapter'), throwsFormatException);
            expect(site.requests, isEmpty);
            approved = true;
            expect(await read('/chapter'), '正文https://other.example/extra');
            expect(await read('/plain'), '无附言');
            await expectLater(read('/empty'), throwsFormatException);
            expect(site.requests.map((u) => u.path), [
              '/chapter',
              '/plain',
              '/empty',
            ]);
          } finally {
            http.close();
          }
        },
        respond: (req) async {
          req.response.headers.contentType = ContentType.html;
          req.response.write(switch (req.uri.path) {
            '/chapter' =>
              '<article>正文尾广告</article><div id="note">头广告https://other.example/extra</div>',
            '/plain' => '<article>无附言</article>',
            _ => '<div id="note">附言</div>',
          });
          await req.response.close();
        },
      );
    },
  );

  test(
    'search and chapter variables survive a separate catalog, persisted task and next page',
    () async {
      final source = parseBookSourceRecord({
        'bookSourceName': '变量测试',
        'bookSourceUrl': 'https://catalogue.fixture.example',
        'searchUrl': '/search?q={{key}}',
        'ruleSearch': {
          'bookList': 'li',
          'name': r'@put:{"bid":"a@data-id"}a@text',
          'bookUrl': '/book/@get:{bid}',
        },
        'ruleBookInfo': {
          'name': r'@put:{"dir":"h1@data-dir"}h1@text',
          'tocUrl': '/@get:{dir}/@get:{bid}',
        },
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': r'@put:{"cid":"a@data-id"}a@text',
          'chapterUrl': '/@get:{dir}/@get:{bid}/@get:{cid}',
          'isVip': 'a@data-vip',
          'isPay': 'a@data-paid',
          'updateTime': 'a@data-time',
        },
        'ruleContent': {
          'content': '@get:{bid}-@get:{cid}-{{chapter.index}}',
          'nextContentUrl': 'a@href',
        },
      });
      await withPublicationCatalogue(
        (fixture) async {
          final http = MediaHttpClient();
          try {
            final client = BookClient(DocumentClient(http));
            final token = CancellationToken();
            final result = await client.books(source, '书', token);
            final book = Book.fromJson(result.single.toJson());
            expect(book.variables, {'bid': '34'});
            final chapters = await client.chapters(source, book, token);
            expect(chapters.map((c) => c.uri.path), ['/toc/34/1', '/toc/34/2']);
            final part = BookChapter.fromJson(
              chapters.last.toJson(),
            ).forDownload();
            expect(part.isVip, isTrue);
            expect(part.isPaid, isTrue);
            expect(part.updatedLabel, '昨天');
            expect(part.index, 1);
            expect(
              await client.text(source, part, token, book: book),
              '34-2-1',
            );
          } finally {
            http.close();
          }
        },
        respond: (request) async {
          request.response.headers.contentType = ContentType.html;
          request.response.write(switch (request.uri.path) {
            '/search' => '<li><a data-id="34">书</a></li>',
            '/book/34' => '<h1 data-dir="toc">书</h1>',
            '/toc/34' =>
              '<li><a data-id="1">一</a></li><li><a data-id="2" data-vip="1" data-paid="true" data-time="昨天">二</a></li>',
            '/toc/34/2' => '<article>正文</article>',
            _ => throw StateError('wrong path'),
          });
          await request.response.close();
        },
      );
    },
  );
  test(
    'mobile variant stays on one reviewed host, direct-only rules do not replace searchable records',
    () {
      final data = {
        'bookSourceUrl': 'https://www.novel.example',
        'bookSourceName': '书库',
        'ruleContent': {'content': 'p@text'},
      };
      final direct = parseBookSourceRecord(data);
      expect(direct.hasSearch, isFalse);
      expect(
        direct.acceptsBookAddress(
          Uri.parse('https://www.novel.example/book/3'),
        ),
        isTrue,
      );
      expect(direct.legado!.cautions, isNotEmpty);
      final mobile = parseBookSourceRecord({
        ...data,
        'searchUrl': 'https://m.novel.example/s?k={{key}}',
        'loginUrl': 'https://www.novel.example/login',
      });
      expect(mobile.endpoint.host, 'm.novel.example');
      expect(mobile.legado!.originalHost, 'www.novel.example');
      expect(mobile.legado!.requiresLogin, isTrue);
      expect(
        () => mobile.resolve(mobile.endpoint, 'https://www.novel.example/foo'),
        throwsFormatException,
      );
      expect(
        () => parseBookSourceRecord({
          ...data,
          'searchUrl': 'https://other.example/s?k={{key}}',
        }),
        throwsFormatException,
      );
      final searchable = {...data, 'searchUrl': '/s?k={{key}}'};
      for (final records in [
        [data, searchable],
        [searchable, data],
      ]) {
        expect(
          parseBookSourceRecords(records).sources.single.hasSearch,
          isTrue,
        );
      }
    },
  );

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
  test(
    'regex row links bind variables and groups together without a second expansion',
    () async {
      final source = _source(
        toc: {
          'chapterList': r':entry\[(\d+)/([^\]|]+)(?:\|([^\]]+))?\]',
          'chapterName': r'@put:{"item":"$1"}$2',
          'chapterUrl': r'/read/@get:{id}/$1?part=@get:{item}&v=$3',
          'updateTime': r'@get:{title}/$1/@get:{suffix}',
        },
      );
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.toc,
          input: 'entry[12/甲|a]entry[13/乙]',
          variables: const {'id': 'book', 'suffix': r'$2'},
        ),
        CancellationToken(),
      );
      expect(page.chapters.map((c) => c.uri.path), [
        '/read/book/12',
        '/read/book/13',
      ]);
      expect(page.chapters.map((c) => c.uri.query), [
        'part=12&v=a',
        'part=13&v=',
      ]);
      expect(page.chapters.map((c) => c.updatedLabel), [
        r'甲/12/$2',
        r'乙/13/$2',
      ]);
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

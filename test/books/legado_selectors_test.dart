import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_rules.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';

BookSource source({Map? search, Map? details, Map? toc, Map? content}) =>
    parseBookSourceRecord({
      'bookSourceName': '来源',
      'bookSourceUrl': 'https://books.example.org/',
      'searchUrl': '/search?q={{key}}',
      'ruleSearch':
          search ?? {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
      'ruleBookInfo': ?details,
      'ruleToc': ?toc,
      'ruleContent': content ?? {'content': 'article@html'},
    });

Future<LegadoPage> parse(BookSource s, LegadoOperation op, String input) =>
    runLegadoJob(
      LegadoJob(s, s.endpoint.resolve('/entry'), op, input: input),
      CancellationToken(),
    );

void main() {
  test(
    'catalog indexes retain long lists and reject overflow before loading',
    () {
      final s = source();
      final r = LegadoRules(
        s,
        s.endpoint,
        '',
        listLimit: bookTransferCatalogLimit + 1,
      );
      expect(
        () => r.catalogLinks(r'$.links[*]', {
          'links': [...List.filled(5000, '/same'), '/last'],
        }),
        throwsFormatException,
      );
      final links = [
        for (var i = 1; i <= bookChapterPageLimit; i++)
          '/catalog/index_$i.html',
      ];
      expect(
        r.catalogLinks(r'$.links[*]', {
          'links': ['', ...links, '/catalog/index_1.html'],
        }),
        links,
      );
      expect(
        () => r.catalogLinks(r'$.links[*]', {
          'links': [...links, '/extra'],
        }),
        throwsFormatException,
      );
    },
  );

  test(
    'scalar replacements see joined values while URL lists stay separate',
    () {
      final s = source();
      final r = LegadoRules(
        s,
        s.endpoint,
        r'''{"LastChapter":"归来","UpdateTime":"昨日","links":["/p1","/p2"]}''',
      );
      expect(r.field(r'$.LastChapter&&$.UpdateTime##\n##•', r.root), '归来•昨日');
      expect(
        r.field(r'{{$.LastChapter&&$.UpdateTime##\n##•}}', r.root),
        '归来•昨日',
      );
      expect(r.chapterLinks(r'$.links[*]##\n##•', r.root), ['/p1', '/p2']);
    },
  );

  test(
    'recursive JSON filters keep chapters in order across multiple volumes',
    () async {
      final s = source(
        toc: {
          'chapterList': r'$..[?(@.hasContent)]',
          'chapterName': r'$.name',
          'chapterUrl': r'/chapter/{{$.id}}',
        },
      );
      final page = await parse(s, LegadoOperation.toc, '''{"parts":[
      {"chapters":[{"hasContent":1,"name":"一","id":1},{"name":"分卷"}]},
      {"chapters":[{"hasContent":1,"name":"二","id":2},{"hasContent":1,"name":"三","id":3}]}
    ]}''');
      expect(page.chapters.map((c) => c.uri.path), [
        '/chapter/1',
        '/chapter/2',
        '/chapter/3',
      ]);
    },
  );
  test(
    'JSON fallback after HTML, bare filters, and nonstandard child steps',
    () async {
      final s = source(
        search: {
          'bookList': r'class.story-item@a||$.list[*]',
          'name': r'text||$.title',
          'bookUrl': r'href||$.link',
          'kind': r'$.styles[*]name||||$.styles',
        },
      );
      final page = await parse(
        s,
        LegadoOperation.books,
        r'''{"list":[{"title":"甲","link":"/book/1","styles":[{"name":"文学"}]}]}''',
      );
      expect(page.books.single.category, '文学');
      expect(page.books.single.uri.path, '/book/1');
      final r = LegadoRules(
        s,
        s.endpoint,
        r'''[{"title":"甲","rating":8.5},{"title":"乙","rating":6},{"idx":2}]''',
      );
      expect(r.elements('.[?(@.title)]', r.root), hasLength(2));
      expect(r.field(r'$[?(@.rating>=8.2)].title', r.root), '甲');
      expect(r.field(r'$.1.title', r.root), '乙');
      expect(r.field(r'$.[0].title', r.root), '甲');
      expect(r.field(r"$['bad.[key]']", {'bad.[key]': '值'}), '值');
      expect(
        r.field(r'$..chapterGroup.1.*.name', {
          'chapterGroup': {
            '1': [
              {'name': '卷一'},
            ],
          },
        }),
        '卷一',
      );
    },
  );
  test('JSON objects retain valid JSON for subsequent Legado rules', () {
    final s = source();
    final r = LegadoRules(
      s,
      s.endpoint,
      r'''{"data":{"name":"甲","books":["一","二"]}}''',
    );
    expect(r.field(r'$.data', r.root), r'''{"name":"甲","books":["一","二"]}''');
    expect(r.field(r'$.data.books.length()', r.root), '2');
    expect(r.field(r'$.data.books.last()', r.root), '二');
    expect(r.field(r'$.data.keys()', r.root), 'name\nbooks');
  });

  test(
    'XPath search fields run against each row, even for relative paths',
    () async {
      final s = source(
        search: {
          'bookList': '@XPath://div[@class="row" and position()>1]',
          'name': '@XPath:div[2]/div/h3/a/@title',
          'bookUrl': '@XPath:div[2]/div/h3/a/@href',
          'author': '@XPath:div[2]/div/span[2]/text()',
        },
      );
      final page = await parse(
        s,
        LegadoOperation.books,
        '''
      <div class="row">表头</div>
      <div class="row"><div></div><div><div><h3><a title="甲" href="/a">更多</a></h3><span>作者</span><span>一</span></div></div></div>
      <div class="row"><div></div><div><div><h3><a title="乙" href="/b">更多</a></h3><span>作者</span><span>二</span></div></div></div>''',
      );
      expect(page.books.map((b) => (b.uri.path, b.title, b.author)), [
        ('/a', '甲', '一'),
        ('/b', '乙', '二'),
      ]);
    },
  );
  test(
    'XPath axis and child predicates skip latest chapters without truncating the catalog',
    () async {
      const html =
          '''<div id="list"><dl><dt>最新</dt><dd><a href="/3">第三章</a></dd>
      <dt>目录</dt><dd><a href="/1">第一章</a></dd><dd><a href="/2">第二章</a></dd><dd><a href="/3">第三章</a></dd></dl></div>
      <ul><li><span>1</span><a href="/1">第一章</a></li><li><a href="/2">第二章</a></li></ul>''';
      for (final selector in [
        '//*[@id="list"]//dt[2]/following-sibling::dd/a',
        '//*[@class="missing"]/li/a||//dt[-1]/following-sibling::dd/a',
        '//dt[last()]/following-sibling::dd/a',
      ]) {
        final s = source(
          toc: {
            'chapterList': selector,
            'chapterUrl': '//@href',
            'chapterName': 'text',
          },
        );
        final page = await parse(s, LegadoOperation.toc, html);
        expect(page.chapters.map((c) => c.uri.path), ['/1', '/2', '/3']);
        final r = LegadoRules(s, s.endpoint, html);
        expect(r.field('//li[span]/a/@href', r.root), '/1');
        expect(
          r.field(
            '/html/body/ul/li[position()>1 and position() < 3]/a/text()',
            r.root,
          ),
          '第二章',
        );
        expect(r.field('//dt[last()-1]/text()', r.root), '最新');
      }
    },
  );
  test(
    'XPath text nodes retain document order without ancestor duplicates',
    () async {
      final s = source(
        content: {
          'content': '//article//text()',
          'nextContentUrl':
              '//a[text()="下一页"]/../following-sibling::li/a/@href',
        },
      );
      const html = '''<article>上<p>甲<b>乙</b>丙</p>下</article>
      <ul><li><a>下一页</a></li><li><a href="/p/2">第二页</a></li></ul>''';
      final r = LegadoRules(s, s.endpoint, html);
      expect(r.field('//p/text()', r.root), '甲\n丙');
      expect(r.field('//p/text()[2]', r.root), '丙');
      expect(r.field('//article//text()', r.root), '上\n甲\n乙\n丙\n下');
      expect(r.field('//article//text()[2]', r.root), '丙\n下');
      expect(r.field('//p/../p/b/text()', r.root), '乙');
      final body = await parse(s, LegadoOperation.content, html);
      expect(body.content, '上\n\n甲\n\n乙\n\n丙\n\n下');
      expect(body.links, ['/p/2']);
    },
  );
  test('XPath previous sibling positions count from the reader navigation', () {
    final s = source();
    final r = LegadoRules(
      s,
      s.endpoint,
      '''
      <div><p>正文</p></div><div>工具栏</div><div>广告</div>
      <section><ul><li><a>下一页</a></li></ul></section>
      <select><option selected value="/1">一</option><option value="/2">二</option></select>''',
    );
    expect(
      r.field(
        '//a[text()="下一页"]/../../../preceding-sibling::div[3]@html',
        r.root,
      ),
      '<div><p>正文</p></div>',
    );
    expect(r.field('//select/option[not(@selected)]/@value', r.root), '/2');
  });

  test(
    'bare Open Graph metadata works for a direct search detail page',
    () async {
      final s = source(
        details: {
          'name': '[property=og:novel:book_name]@content',
          'author': 'meta[property=og:novel:author]@content',
          'intro': r'[property$=og:description]@content',
          'kind':
              '[property=og:novel:category],[property=og:novel:status]@content',
          'coverUrl': '[@property="og:image"]@content',
        },
      );
      final b = (await parse(s, LegadoOperation.books, '''
      <meta property="og:novel:book_name" content="北行记">
      <meta property="og:novel:author" content="甲">
      <meta property="og:image" content="/cover.jpg">
      <meta property="og:description" content="简介">
      <meta property="og:novel:category" content="游记">
      <meta property="og:novel:status" content="完结">''')).books.single;
      expect(b.title, '北行记');
      expect(b.author, '甲');
      expect(b.description, '简介');
      expect(b.cover, 'https://books.example.org/cover.jpg');
      expect(b.category, contains('游记'));
      expect(b.category, contains('完结'));
    },
  );
  test(
    'unquoted attributes and special classes select the intended row and content',
    () async {
      final s = source(
        search: {
          'bookList': '[class=nav clearfix] a[href*=/segment/]',
          'name': 'a.item[href^=/segment/]@text## .*',
          'author': 'class.hover:text-primary.0@text',
          'bookUrl': 'a.item@href',
        },
      );
      final b = (await parse(
        s,
        LegadoOperation.books,
        '''
      <div class="nav clearfix"><a href="/other">菜单</a>
      <a class="item" href="/segment/1">书名 <i class="hover:text-primary">作者</i></a></div>''',
      )).books.single;
      expect([b.title, b.author, b.uri.path], ['书名', '作者', '/segment/1']);
      final r = LegadoRules(
        s,
        s.endpoint,
        '''<div style="text-indent: 2em;" class="text_content_box 18">正文</div><a href="/segment/2">甲</a><a href="/segment/3">乙</a>''',
      );
      expect(r.field('div[style=text-indent: 2em;]@text', r.root), '正文');
      expect(r.field('class.text_content_box 18@text', r.root), '正文');
      expect(r.field('a[href*=/segment/]:last@text', r.root), '乙');
      expect(r.field('a:first@href', r.root), '/segment/2');
      expect(r.field('div::text', r.root), '正文');
    },
  );
  test(
    'a space in search and body cleanup is part of the replacement pattern',
    () {
      final s = source();
      final r = LegadoRules(s, s.endpoint, '<p>新书 / 历史</p>');
      expect(r.field('p@text## +/? +##,', r.root), '新书,历史');
      expect(r.field('p@text## ##,', r.root), '新书,/,历史');
      expect(r.cleanContent('甲乙', '##乙## 丙'), '甲 丙');
      expect(r.cleanContent('甲 广告乙', '## 广告'), '甲乙');
    },
  );
}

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
  _detailAndRegexTests();
  _joinedFields();
  test(
    'only matching category labels can change script list boundaries',
    () async {
      final s = source(details: {'name': 'h1@text', 'kind': 'i@text'});
      final book = (await parse(
        s,
        LegadoOperation.details,
        '<h1>示例</h1><i>古代 言情</i><i>完结</i>',
      )).books.single;
      expect(book.category, '古代 言情 完结');
      expect(book.legadoKind, '古代 言情,完结');
      expect(Book.fromJson(book.toJson()).legadoKind, book.legadoKind);
      for (final invalid in [
        null,
        ['外部内容', '完结'],
        ['古代 言情', 1],
        ['', book.category],
      ]) {
        expect(
          Book.fromJson({...book.toJson(), 'legadoKinds': invalid}).legadoKind,
          book.category,
        );
      }
      expect(
        book.withDetails(Book(s.id, s.kind, '', '', book.uri)).legadoKind,
        book.legadoKind,
      );
    },
  );
  test('numeric word counts use Legado units for scripts', () {
    expect(
      [
        '',
        '0',
        '320',
        '10000',
        '10001',
        '10500',
        '11500',
        '120000',
        '连载中',
      ].map(legadoWordCount),
      ['', '', '320字', '10000字', '1万字', '1万字', '1.2万字', '12万字', '连载中'],
    );
  });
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

void _detailAndRegexTests() {
  test(
    'only a single local result may use the search page when its link is missing',
    () async {
      const row = '<li><a>春秋</a></li>';
      for (final declared in [false, true]) {
        final s = source(
          search: {
            'bookList': 'li',
            'name': 'a@text',
            if (declared) 'bookUrl': 'a@href',
          },
        );
        final one = await parse(s, LegadoOperation.books, row);
        expect(one.books.single.uri, s.endpoint.resolve('/entry'));
        final many = await parse(
          s,
          LegadoOperation.books,
          '$row<li><a>冬夏</a></li>',
        );
        expect(many.books, isEmpty);
        final external = await runLegadoJob(
          LegadoJob(
            s,
            Uri.parse('https://search.example.org/query'),
            LegadoOperation.books,
            input: row,
          ),
          CancellationToken(),
        );
        expect(external.books, isEmpty);
      }
    },
  );
  test(
    'search and detail introductions become plain text before binding or clipping',
    () async {
      final s = source(
        search: {
          'bookList': 'li',
          'name': 'a@text',
          'intro': 'summary@html',
          'bookUrl': 'a@href',
        },
        details: {'name': 'h2@text', 'intro': '#intro@html'},
      );
      final page = await parse(
        s,
        LegadoOperation.books,
        r'<li><a href="/one">春秋</a><summary>首段&nbsp;&amp;&nbsp;说明<br>末段<!--省略--></summary></li>',
      );
      expect(page.books.single.description, '首段 & 说明 末段');
      final details = await parse(
        s,
        LegadoOperation.details,
        r'<h2>春秋</h2><div id="intro"><p>第一段</p><p>第二段\r\n第三段</p></div>',
      );
      expect(details.books.single.description, '第一段 第二段 第三段');
    },
  );

  test(
    'book info keeps all meta tags for direct matches and a separate TOC',
    () async {
      final s = source(
        details: {
          'init': 'meta',
          'name': '[property="og:novel:book_name"]@content',
          'author': '[property="og:novel:author"]@content',
          'intro': '[property="og:description"]@content',
          'tocUrl': '[property="og:novel:read_url"]@content',
        },
      );
      const input =
          '<meta charset="UTF-8"><meta property="og:novel:book_name" content="雪">'
          '<meta property="og:novel:author" content="羽">'
          '<meta property="og:description" content="无声">'
          '<meta property="og:novel:read_url" content="/catalog/7">';
      final result = await parse(s, LegadoOperation.books, input);
      final book = result.books.single;
      expect(book.title, '雪');
      expect(book.author, '羽');
      expect(book.description, '无声');
      final toc = await parse(s, LegadoOperation.toc, input);
      expect(toc.separateToc, isTrue);
      expect(toc.links.single, 'https://books.example.org/catalog/7');
    },
  );

  test(
    'combined detail sections keep order, limit scope and preserve original catalog',
    () async {
      final s = source(
        details: {
          'init': '.BookInfo&&.AuthorInfo&&dl.NewsChapter',
          'name': 'img.0@alt',
          'author': 'img.1@alt',
          'lastChapter': 'li:last-of-type a@text',
        },
        toc: {
          'chapterList': '.outside a',
          'chapterName': 'text',
          'chapterUrl': 'href',
        },
      );
      const html =
          '<img alt="干扰"><div class="outside"><a href="/1">首章</a></div>'
          '<section class="AuthorInfo"><img alt="作者"></section>'
          '<section class="BookInfo"><img alt="书名"></section>'
          '<dl class="NewsChapter"><dd><ul><li><a>最新</a></li></ul></dd></dl>';
      final book = (await parse(s, LegadoOperation.details, html)).books.single;
      expect(book.title, '书名');
      expect(book.author, '作者');
      expect(book.latestChapter, '最新');
      expect(
        (await parse(s, LegadoOperation.toc, html)).chapters.single.uri.path,
        '/1',
      );
    },
  );

  test(
    'JSON detail initialization retains arrays for indexed fields',
    () async {
      final s = source(
        details: {
          'init': r'$.data',
          'name': r'$[0].name',
          'author': r'$[1].author',
        },
      );
      final page = await parse(
        s,
        LegadoOperation.details,
        '{"data":[{"name":"新书"},{"author":"风"}]}',
      );
      expect(page.books.single.title, '新书');
      expect(page.books.single.author, '风');
    },
  );

  test(
    'bare regex sees raw HTML attributes, details, TOC links and next page variables',
    () async {
      final s = source(
        search: {
          'bookList': 'li',
          'name': 'b@text',
          'author': r'##作者：([^<]+)<##$1###',
          'bookUrl': r'##data-url="([^"]+)"##$1###',
        },
        details: {'name': 'h1@text', 'wordCount': r'##(\d+)字</span>##$1###'},
        toc: {
          'chapterList': 'ul a',
          'chapterName': r'text##(?<=\d章\h)\d+、',
          'chapterUrl': 'href',
          'nextTocUrl': r'##href="([^"]+)">&gt;</a>##$1###',
        },
        content: {
          'content': 'p@text',
          'nextContentUrl': r'##var nextpage="([^"]*)"##$1###',
        },
      );
      final results = await parse(
        s,
        LegadoOperation.books,
        '<li data-url="/a"><b>寒</b>作者：甲<i></i></li>'
        '<li data-url="/b"><b>春</b>作者：乙<i></i></li>',
      );
      expect(results.books.map((b) => b.uri.path), ['/a', '/b']);
      expect(results.books.map((b) => b.author), ['甲', '乙']);
      final book = (await parse(
        s,
        LegadoOperation.details,
        '<h1>寒</h1><span>320字</span>',
      )).books.single;
      expect(book.wordCount, '320');
      final toc = await parse(
        s,
        LegadoOperation.toc,
        '<ul><li><a href="/r1">第1章　1、回家</a></li></ul><a href="/p2">&gt;</a>',
      );
      expect(toc.chapters.single.title, isNot(contains('1、')));
      expect(toc.links, ['/p2']);
      final page = await parse(
        s,
        LegadoOperation.content,
        '<script>var nextpage="/next";throw Error()</script><p>正文</p>',
      );
      expect(page.content, '正文');
      expect(page.links, ['/next']);
    },
  );

  test('Android regex whitespace, symbols, escapes and capture delimiters', () {
    final s = source();
    final rules = LegadoRules(s, s.endpoint, '');
    expect(rules.cleanContent('a　b\u00a0c\\hd', r'##[\h，]+##-'), 'a-b-c\\hd');
    expect(rules.cleanContent('a\\h b', r'##\\h##-'), 'a- b');
    expect(rules.cleanContent('第1章❄', r'##[\p{So}+]'), '第1章');
    expect(rules.cleanContent('前\r\n后', r'##\R##/'), '前/后');
    expect(rules.field(r'''##["'](\d+)##$1###''', 'a"77'), '77');
  });
}

void _joinedFields() {
  test(
    'archived date and final-paragraph rules run on the complete scalar once',
    () async {
      final s = source();
      final json = LegadoRules(
        s,
        s.endpoint,
        r'''{"lastchaptername":"归来","lastchaptertime":"2026-12-18 08:00"}''',
      );
      expect(
        json.field(
          r'$.lastchaptername&&$.lastchaptertime##\s+(\d+-\d+-\d+).*##（$1）',
          json.root,
        ),
        '归来（2026-12-18）',
      );
      final page = await parse(
        source(
          content: {
            'content':
                r'id.booktxt@p!0@html##本站.*最新章节！|：，，|\?本书作者.*?提醒您最新最全.*|$##❤️',
          },
        ),
        LegadoOperation.content,
        '<div id="booktxt"><p>题头</p><p>甲</p><p>乙</p></div>',
      );
      expect(page.content, '甲\n\n乙\n\n❤️');
    },
  );
  test(
    'first match, templates and put see all scalar values, but lists retain each replacement',
    () {
      final s = source();
      final parser = LegadoRules(
        s,
        s.endpoint,
        '<i>旧页</i><i>正文</i><i>下一页</i><i>正文</i>',
      );
      final root = parser.root;
      expect(parser.field(r'i@text##旧页\s+正文\s+下一页##目录', root), '目录\n正文');
      expect(parser.field(r'i@text##(正文)##$1###', root), '正文');
      expect(parser.field(r'i@text##^##首段', root), '首段旧页\n正文\n下一页\n正文');
      expect(
        parser.field(r'i@text##^##首段', root, stringList: true),
        '首段旧页\n首段正文\n首段下一页\n首段正文',
      );
      expect(parser.field(r'共{{@@i@text}}', root), '共旧页\n正文\n下一页\n正文');
      parser.field('@put:{labels:i@text}i@text', root);
      expect(parser.snapshot()['labels'], '旧页\n正文\n下一页\n正文');
    },
  );
  test(
    'a URL uses the first nonblank attribute and a list skips duplicates before applying rules',
    () {
      final s = source();
      final parser = LegadoRules(
        s,
        s.endpoint,
        '<a></a><a href="  "></a><a href="/one"></a><a href="/one"></a><a href="/two"></a>',
      );
      const rule = 'a@href##^/##/read/';
      expect(parser.field(rule, parser.root, single: true), '/read/one');
      expect(parser.field(rule, parser.root), '/read/one\n/two');
      expect(parser.chapterLinks(rule, parser.root), [
        '/read/one',
        '/read/two',
      ]);
      expect(parser.rawValues('a@href', parser.root), ['/one', '/two']);
      expect(
        parser.field(r'a@href##(/two)##$1###', parser.root, single: true),
        isEmpty,
      );
    },
  );
  test('node limits are checked before duplicate links disappear', () {
    final s = source();
    final parser = LegadoRules(
      s,
      s.endpoint,
      '<a href="/p">页</a>' * 5001 + '<a href="/last">末页</a>',
      chapterContent: true,
    );
    expect(
      () => parser.chapterLinks('a@href', parser.root),
      throwsFormatException,
    );
  });
  test('grouped markup and replacements reject a truncated chapter', () {
    final s = source();
    final parser = LegadoRules(
      s,
      s.endpoint,
      '<p>段</p>' * 5001,
      chapterContent: true,
    );
    for (final rule in ['p@html', 'p@text##段##章']) {
      expect(
        () => parser.field(rule, parser.root, long: true),
        throwsFormatException,
        reason: rule,
      );
    }
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_html.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_css.dart';
import 'package:zero_player/features/books/data/legado/legado_jsoup.dart';
import 'package:zero_player/features/books/data/legado/legado_markup.dart';
import 'package:zero_player/features/books/data/legado/legado_script_budget.dart';
import 'package:zero_player/features/books/data/legado/legado_script_dom.dart';
import 'package:zero_player/features/books/data/legado/legado_script_pattern.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';

void main() {
  _selfClosingTags();
  _scriptDomTests();
  _textTests();
  final doc = parseBookHtml(
    '<ul>${List.generate(6, (i) => '<li>$i</li>').join()}</ul>',
  );
  Iterable<String> numbers(String pattern) => selectLegadoCss(
    doc,
    pattern,
    list: true,
  ).cast<Element>().map((e) => e.text);

  test(
    'legacy colon lists exclude positions, bracket ranges are inclusive',
    () {
      expect(numbers('tag.li!0:-1'), ['1', '2', '3', '4']);
      expect(numbers('li.5:2:0:2'), ['5', '2', '0']);
      expect(numbers('li[!0:2,-1]'), ['3', '4']);
      expect(numbers('li[-1:0:2]'), ['5', '3', '1']);
      expect(numbers('li[1:5:-4]'), ['1', '3', '5']);
      expect(numbers('li[8:10,-9:-7]'), isEmpty);
      expect(numbers('li'), ['0', '1', '2', '3', '4', '5']);
    },
  );

  test('an old table of contents skips all twelve recommended links', () async {
    final source = parseBookSourceRecord({
      'bookSourceName': '目录复现',
      'bookSourceUrl': 'https://books.example',
      'searchUrl': '/q?keyword={{key}}',
      'ruleToc': {
        'chapterList': 'tag.dd!0:1:2:3:4:5:6:7:8:9:10:11@a',
        'chapterName': 'text',
        'chapterUrl': 'a@href',
        'nextTocUrl': r'a:matches(下[一\s]*页):not([href~=^javascript])@href',
      },
      'ruleContent': {'content': 'p!0:-1@text'},
    });
    final toc = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.toc,
        input: [
          '<dl>',
          for (var i = 0; i < 15; i++) '<dd><a href="/$i">章$i</a></dd>',
          '</dl><a href="javascript:void(0)">下一页</a><a href="/next">下 页</a>',
        ].join(),
      ),
      CancellationToken(),
    );
    expect(toc.chapters.map((c) => c.title), ['章12', '章13', '章14']);
    expect(toc.links, ['/next']);
    final chapter = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.content,
        input: '<p>上一章</p><p>甲</p><p>乙</p><p>下一章</p>',
      ),
      CancellationToken(),
    );
    expect(chapter.content, '甲\n\n乙');
  });

  test(
    'nested predicates preserve the document, sibling order and attributes',
    () {
      final page = parseBookHtml('''
      <article><p>头</p><span>备注</span><p>甲</p><p>乙</p></article>
      <article><span>简介</span><p>第一</p><p>第二</p></article>
      <ul><li><a href="/book2">书名</a></li><li><b>分类</b></li><li>作者。<b>甲</b></li></ul>
    ''');
      final initial = page.outerHtml;
      Iterable<Object?> values(String rule) =>
          selectLegadoCss(page, rule, list: false);
      expect(values('article:nth-of-type(2) p:nth-of-type(2)@text'), ['第二']);
      expect(values('article:has(>p:containsOwn(乙)) > p:last-of-type@text'), [
        '乙',
      ]);
      expect(values('li:not(:has(b))@a@href'), ['/book2']);
      expect(values('li:has(a[href~=book2])~li:lt(2)@text'), ['分类']);
      expect(values('li:matchesOwn(者。)@ownText'), ['作者。']);
      expect(values('li:not(:matches(甲|分类))@text'), ['书名']);
      expect(values('li:eq(2),li:eq(0)@text'), ['书名', '作者。甲']);
      expect(values('a@html'), ['<a href="/book2">书名</a>']);
      expect(page.outerHtml, initial);
      expect(() => values('li:eq(x)@text').toList(), throwsFormatException);
    },
  );
}

void _scriptDomTests() {
  test('grouped chapter selectors include the current row exactly once', () {
    // Results checked with Element.select in Jsoup 1.23.2.
    final doc = html.parse('''
      <div id="chapterList"><p class="non" id="p">卷</p>
      <a data-title="" id="a" href="/a"><span id="s" data-count="12">甲</span></a>
      <summary id="z">更多</summary></div>''');
    final scope = doc.querySelector('#a')!;
    final expected = <String, List<String>>{
      'a[data-title], p.non, summary': ['a'],
      '[data-title]': ['a'],
      '[DaTa-TitLe]': ['a'],
      '[href][data-title]': ['a'],
      'a[href],span, [data-title]': ['a', 's'],
      'a[data-title] > span[data-count]': ['s'],
      'div a,span': ['s'],
      'a:first-child': [],
      'a:nth-child(2)': ['a'],
      'a:last-child': [],
      'a:not([hidden])': ['a'],
      'a:has(>span[data-count])': ['a'],
      '[^data-]': ['a', 's'],
      'span,[data-count]': ['s'],
      'a, #a, [data-title]': ['a'],
      'a:not([data-title]),span': ['s'],
    };
    for (final entry in expected.entries) {
      expect(
        legadoCssQuery(scope, entry.key).map((e) => e.id),
        entry.value,
        reason: entry.key,
      );
    }
  });

  test(
    'relative :has walks back to its subject for lists, siblings and nested groups',
    () {
      final doc = html.parse('''
      <div id="outer"><section id="one"><ol><li>甲<a href="/a">正文</a></li></ol></section></div>
      <section id="two"><div><ol><li><a>正文</a></li></ol></div></section>
      <section id="three"><h2>下一卷</h2><p>正文</p></section>
      <section id="four"><p>尾声</p></section>''');
      Iterable<String> ids(String query) =>
          legadoCssQuery(doc, query).map((e) => e.id);
      expect(ids('section:has(> ol > li a)'), ['one']);
      expect(ids('section:has(ol > li a)'), ['one', 'two']);
      expect(ids('section:has(> ol > li a, > h2 + p)'), ['one', 'three']);
      expect(ids('section:has(+ section#four)'), ['three']);
      expect(ids('section:has(~ section#four)'), ['two', 'three']);
      expect(ids('section:not(:has(li:matchesOwn(甲), h2))'), ['two', 'four']);
      expect(legadoCssQuery(doc.querySelector('#outer')!, '> ol'), isEmpty);
      expect(legadoCssQuery(doc.querySelector('#one')!, '> ol'), hasLength(1));
      expect(
        () => ids('section:has(${List.filled(33, 'li').join(',')})').toList(),
        throwsFormatException,
      );
    },
  );

  test('script html resets indentation after editing the parsed copy', () {
    final nodes = LegadoScriptDom(LegadoScriptBudget());
    final copy = nodes.decode(
      nodes.parse(
        '<article><p>  文  章 </p><h3>说明</h3>'
        '<div> 甲 <br> 乙 </div><pre>  丙 \n  丁  </pre></article>',
      ),
    );
    Object? pick(String selector) =>
        nodes.decode((nodes.select(selector, copy, 1) as List).single);
    final article = pick('article');
    nodes.read('remove', pick('h3'));
    expect(
      nodes.read('html', article),
      '<p>文 章</p>\n<div>\n 甲\n <br>\n 乙\n</div>\n<pre>  丙 \n  丁  </pre>',
    );
    expect(nodes.read('html', pick('pre')), '丙 \n  丁');
    expect(
      nodes.read('outerHtml', pick('div')),
      '<div>\n 甲\n <br>\n 乙\n</div>',
    );
    expect(
      nodes.read('html', copy),
      startsWith('<html>\n <head></head>\n <body>\n  <article>'),
    );
    expect(nodes.read('outerHtml', copy), nodes.read('html', copy));
    expect(nodes.read('html', pick('div')), '甲\n<br>\n乙');
    nodes.update('html', [nodes.encode(article), '<br>  乙']);
    expect(nodes.read('html', article), '<br>\n 乙');
  });

  test(
    'only copies are editable and cleanup does not change the source tree',
    () {
      final nodes = LegadoScriptDom(LegadoScriptBudget());
      final doc = html.parse('<div>原文</div>');
      final original = doc.querySelector('div')!;
      expect(
        () => nodes.update('text', [nodes.encode(original), '替换']),
        throwsFormatException,
      );
      expect(() => nodes.read('remove', original), throwsFormatException);
      final copy = nodes.decode(nodes.parse(doc.outerHtml));
      final picked = nodes.select('div', copy, 1) as List;
      nodes.update('html', [
        picked.single,
        '<i>保留</i><script>跳过</script><b hidden>隐藏</b>',
      ]);
      final node = nodes.decode(picked.single);
      expect(nodes.read('text', node), '保留');
      expect(nodes.read('html', node), '<i>保留</i>');
      expect(original.text, '原文');
      expect(() => nodes.select('*', copy, 1), throwsFormatException);
      expect(() => nodes.select('x' * 4097, copy, 10), throwsFormatException);
    },
  );

  test(
    'regex templates handle multiline expressions, escapes, flags and JS strings',
    () {
      const input = r'''// ignored.match(/{{a}}/)
      const s="ignored.replace(/{{b}}/)";
      result.replace(/^{{title}}[\s/]+{{
        title.replace(/a\/b/g,'')
      }}$/gi,'').match(/demo/);''';
      final values = <String>[];
      final actual = bindLegadoPatterns(
        input,
        (value) => value == 'title' ? '字/号' : value,
        (value) {
          values.add(value);
          return 'bound';
        },
      );
      expect(values, [r"^字/号[\s/]+title.replace(/a\/b/g,'')$"]);
      expect(
        actual,
        contains("replace(new RegExp(bound,'gi'),'').match(/demo/)"),
      );
      expect(actual, contains('ignored.replace(/{{b}}/)'));
      expect(actual, isNot(contains('字/号')));
    },
  );
}

void _textTests() {
  test(
    'Jsoup label boundaries, own text and direct text nodes follow the same extraction rules',
    () {
      // Compared with org.jsoup 1.23.2 (the Legado dependency).
      for (final (input, text, own, nodes) in [
        ('上<span>内</span>下<span>末</span>尾', '上内下末尾', '上下尾', '上\n下\n尾'),
        ('甲  乙 <b>丙</b>  丁  ', '甲 乙 丙 丁', '甲 乙 丁', '甲 乙\n丁'),
        ('<p>第一</p><p>第二</p><br>第三', '第一 第二 第三', '第三', '第三'),
        ('首<br>次<br/><em>结尾</em>末', '首 次 结尾末', '首 次 末', '首\n次\n末'),
        ('首<div>第<i>一</i></div>末<span>内文</span>', '首 第一 末内文', '首末', '首\n末'),
        (
          '甲<!--comment-->乙<br>丙<span>丁</span> 戊',
          '甲乙 丙丁 戊',
          '甲乙 丙 戊',
          '甲\n乙\n丙\n戊',
        ),
        (
          '头&nbsp; \n &nbsp;顶\u3000\u3000字\u200b\u00ad符尾',
          '头 顶　　字符尾',
          '头 顶　　字符尾',
          '头 顶　　字符尾',
        ),
        ('甲\n\n乙 \t 丙  \r\n丁\u00a0戊', '甲 乙 丙 丁 戊', '甲 乙 丙 丁 戊', '甲 乙 丙 丁 戊'),
      ]) {
        final page = parseBookHtml('<section>$input</section>');
        String field(String suffix) =>
            selectLegadoCss(page, 'section@$suffix', list: false).single
                as String;
        expect(field('text'), text, reason: input);
        expect(field('ownText'), own, reason: input);
        expect(field('textNodes'), nodes, reason: input);
      }
    },
  );

  test(
    'contains and matches share normalized text and whole text retains raw line breaks',
    () {
      final page = parseBookHtml(
        '<article>甲  乙<br>丙<span>丁</span>戊</article><pre>一  二\n  三</pre>',
      );
      expect(legadoCssQuery(page, 'article:contains(甲 乙 丙丁戊)'), hasLength(1));
      expect(legadoCssQuery(page, 'article:containsOwn(甲 乙 丙戊)'), hasLength(1));
      expect(legadoCssQuery(page, r'article:matches(^甲 乙 丙丁戊$)'), hasLength(1));
      expect(
        legadoCssQuery(page, r'article:matchesWholeOwnText(^甲  乙\n丙戊$)'),
        hasLength(1),
      );
      expect(
        legadoCssQuery(page, 'article:containsWholeText(甲  乙)'),
        hasLength(1),
      );
      expect(legadoCssQuery(page, 'article:containsWholeText(甲 乙)'), isEmpty);
      expect(
        selectLegadoCss(page, 'pre@text', list: false).single,
        '一  二\n  三',
      );
    },
  );
}

void _selfClosingTags() {
  test(
    'source HTML closes non-void tags only when the tokenizer sees a trailing slash',
    () {
      final markup = LegadoMarkup();
      const sample =
          '<a href="/one"/>甲<a href=/two/>乙<a href=/three />丙'
          '<A title="a/>b" href="four" />丁<span class=x />戊';
      final page = markup.parse(sample);
      final anchors = page.querySelectorAll('a');
      expect(anchors.map((e) => e.text), ['', '乙', '', '']);
      expect(anchors.map((e) => e.attributes['href']), [
        '/one',
        '/two/',
        '/three',
        'four',
      ]);
      expect(anchors.last.attributes['title'], 'a/>b');
      expect(page.querySelector('span')!.text, isEmpty);
      expect(page.body!.text, '甲乙丙丁戊');
      expect(parseBookHtml(sample).querySelector('a')!.text, '甲');
    },
  );
  test(
    'comments, quoted tags and raw text are inert in both views of a row',
    () {
      const sample =
          '<!-- <a/> --><div title="<span/>"><script>"<a/>"</script>'
          '<p>甲<span/>乙</p><style>.a{content:"<a/>"}</style></div>';
      final markup = LegadoMarkup();
      final row = markup.parse(sample).querySelector('div')!;
      expect(row.querySelector('span')!.text, isEmpty);
      expect(row.text, '甲乙');
      expect(row.attributes['title'], '<span/>');
      final raw = markup.scope(row) as Element;
      expect(raw.querySelector('script')!.text, '"<a/>"');
      expect(raw.querySelector('style')!.text, '.a{content:"<a/>"}');
      expect(raw.querySelector('span')!.text, isEmpty);
      expect(raw.querySelector('a'), isNull);
      for (final name in ['script', 'title', 'style', 'textarea']) {
        final page = markup.parse('<$name/>正文<p>末</p>');
        expect(page.body!.text, '正文末', reason: name);
      }
    },
  );
  test(
    'chapter, navigation and XPath selectors see the same empty placeholder',
    () async {
      final source = parseBookSourceRecord({
        'bookSourceName': '空锚点',
        'bookSourceUrl': 'https://rows.fixture.example',
        'searchUrl': '/search',
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'span@text||b@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {
          'content': '//article/p/text()',
          'nextContentUrl': 'nav a:matches(下一页)@href',
        },
      });
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.toc,
          input: '<li><a href="/1"/><span/><b>春秋</b></li>',
        ),
        CancellationToken(),
      );
      expect(page.chapters.single.title, '春秋');
      expect(page.chapters.single.uri.path, '/1');
      final part = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.content,
          chapter: page.chapters.single,
          input:
              '<article><p><a href="/ignore"/>段落正文</p></article>'
              '<nav><a href="/skip"/>下一页<a href="/ok">下一页</a><a href="/chapter">下一章</a></nav>',
        ),
        CancellationToken(),
      );
      expect(part.content, '段落正文');
      expect(part.links, ['/ok']);
    },
  );
}

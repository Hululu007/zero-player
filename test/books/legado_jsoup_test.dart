import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_html.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_css.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';

void main() {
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

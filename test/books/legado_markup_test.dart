import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_chapter_pages.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_css.dart';
import 'package:zero_player/features/books/data/legado/legado_rules.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';

BookSource _source(String rule) => parseBookSourceRecord({
  'bookSourceName': '标记提取',
  'bookSourceUrl': 'https://markup.fixture.example',
  'searchUrl': '/search?q={{key}}',
  'ruleContent': {'content': rule},
});

const _page = '''<style>.theme{color:red}</style>
<div id="nr_content">春<script>throw Error("never")</script><style>.a{color:blue}</style><p>秋</p>
  <b hidden>隐藏</b><iframe src="/other"></iframe><template>不显示</template></div>''';

LegadoRules _parser(String input) {
  final s = _source('style@all&&#nr_content@all');
  return LegadoRules(s, s.endpoint, input, chapterContent: true);
}

void main() {
  test('markup keeps Jsoup line boundaries and attribute escaping', () {
    final doc = html.parse(
      '<div><p> 甲 <br> 乙 </p><pre>  A  \n B</pre>'
      '<img src="p?a&amp;b" alt="&quot;X&quot;"></div>',
    );
    for (final field in ['html', 'all']) {
      expect(
        selectLegadoCss(doc, 'div@$field', list: false).single,
        '<div>\n <p>甲\n  <br>\n  乙</p>\n <pre>  A  \n B</pre>\n'
        ' <img src="p?a&amp;b" alt="&quot;X&quot;">\n</div>',
      );
    }
    expect(
      selectLegadoCss(doc, 'div@html', list: false, groupFields: false).single,
      doc.querySelector('div')!.outerHtml,
    );
  });

  test('inline spaces and white space entities survive markup selection', () {
    final doc = html.parse(
      '<article><!--注-->  一  <b>二</b>  三  </article>'
      '<p> A&nbsp;&nbsp;  B<br> C </p><p> 甲  乙 </p>',
    );
    expect(
      selectLegadoCss(doc, 'article,p@html', list: false).single,
      '<article>\n <!--注-->\n 一 <b>二</b> 三\n</article>\n'
      '<p>A&nbsp;&nbsp; B\n <br>\n C</p>\n<p>甲 乙</p>',
    );
  });

  test(
    'a two-line footer replacement cannot swallow another paragraph',
    () async {
      final s = _source(r'#chaptercontent@html##请收藏.*\n.*');
      final result = await runLegadoJob(
        LegadoJob(
          s,
          s.endpoint,
          LegadoOperation.content,
          input: '<div id="chaptercontent"><p>原文</p>请收藏本站<br>接下来的正文</div>',
        ),
        CancellationToken(),
      );
      expect(result.content, '原文\n\n接下来的正文');
    },
  );

  test('deep markup is rejected before constructing a partial result', () {
    final doc = html.parse('${'<div>' * 300}正文${'</div>' * 300}');
    expect(
      () => selectLegadoCss(doc, 'all', list: false).single,
      throwsA(isA<BookChapterPageException>()),
    );
  });

  test(
    'all preserves data nodes for rules and html suppresses descendants without mutating the selection',
    () {
      final rules = _parser(_page);
      String get(String rule) => rules.field(rule, rules.root);
      final normal = get('#nr_content@html');
      expect(normal, contains('秋'));
      expect(normal, isNot(contains('<script')));
      expect(normal, isNot(contains('<style')));
      final all = get('#nr_content@all');
      expect(all, contains('<script>throw Error("never")</script>'));
      expect(all, contains('<style>.a{color:blue}</style>'));
      expect(all, isNot(contains('隐藏')));
      expect(all, isNot(contains('不显示')));
      expect(all, isNot(contains('iframe')));
      expect(get('#nr_content@html'), normal);
      expect(get('#nr_content@all'), all);
      expect(
        get('style@all&&#nr_content@all'),
        startsWith(
          '<style>.theme{color:red}</style>\n<style>.a{color:blue}</style>\n<div',
        ),
      );
      expect(get('style@html'), get('style@all'));
      expect(get('script@text'), isEmpty);
      expect(get('style@textNodes'), isEmpty);
      expect(get('#nr_content@text'), '春 秋');
      expect(rules.elements('script,style', rules.root), isEmpty);
    },
  );
  test(
    'html strips embedded data on pre-parsed DOM without changing later all, including nested matches',
    () {
      final doc = html.parse(
        '<article><div>A<script>ignored()</script>B<style>.x{}</style></div></article>',
      );
      final original = doc.outerHtml;
      String select(String rule) =>
          selectLegadoCss(doc, rule, list: false).single as String;
      expect(select('article,div@html'), isNot(contains('ignored')));
      expect(select('article,div@html'), isNot(contains('.x')));
      expect(select('article@all'), contains('ignored()'));
      expect(doc.outerHtml, original);
    },
  );
  test(
    'repeated row markup remains scoped to its own instance after ordinary selectors',
    () {
      const item = '<li><a href="book">书</a><script>const item=';
      final rules = _parser(
        '<ul><script>var x</script>${item}1;</script></li>${item}2;</script></li></ul>',
      );
      final rows = rules.elements('li', rules.root).cast<dom.Element>();
      expect(rows, hasLength(2));
      for (final i in [1, 0, 1]) {
        final row = rows[i];
        expect(
          rules.field('script@all', row),
          '<script>const item=${i + 1};</script>',
        );
        expect(rules.field('all', row), contains('item=${i + 1};'));
        expect(rules.field('html', row), isNot(contains('item=')));
        expect(row.children.length, 1);
      }
      final group = rules.detailScope('li', rules.root);
      expect(
        rules.field('script@all', group),
        '<script>const item=1;</script>\n<script>const item=2;</script>',
      );
      expect(rules.field('li@text', group), '书\n书');
    },
  );
  test(
    'markup can be consumed by a replacement without making page data reader text or images',
    () async {
      Future<LegadoPage> chapter(String rule, String page) {
        final s = _source(rule);
        return runLegadoJob(
          LegadoJob(
            s,
            s.endpoint,
            LegadoOperation.content,
            input: page,
            keepImages: true,
          ),
          CancellationToken(),
        );
      }

      final raw = await chapter(
        r'style@all&&#nr_content@all##<style>\.theme\{color:red\}</style>##题记',
        _page,
      );
      expect(raw.content, '题记\n\n春\n\n秋');
      final result = await chapter(
        'article@all',
        '''<article>夏<script>fetch('/never'); '<img src="/ad">';</script>
    <style>span{background:url(/ad)}</style><p>冬</p></article>''',
      );
      expect(result.content, '夏\n\n冬');
      expect(result.illustrations, isEmpty);
    },
  );
}

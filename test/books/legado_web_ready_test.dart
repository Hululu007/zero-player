import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:zero_player/features/books/data/legado/legado_web_ready.dart';

void main() {
  test(
    'readiness checks the visible selector prefix without running dynamic rules',
    () {
      final doc = html.parse(
        '<div class="reader" data-marker="x||y"><script>unknown()</script></div>',
      );
      bool Function()? probe(String rule) =>
          legadoWebReady(LegadoWebTarget.chapter, {'content': rule}, doc);
      for (final unsupported in [
        '@js:java.ajax("/text")',
        '<js>java.getString("main@text")</js>',
        '{{java.getString("p@text")}}',
        r'$.items[*]',
        'p@text||@xpath://div',
        'p@text&&div@text',
        '@put:{"x":"a@text"}p@text',
        List.filled(13, 'p@text').join('||'),
      ]) {
        expect(probe(unsupported), isNull, reason: unsupported);
      }
      final ready = probe(r'''@css:.missing@html||[data-marker="x||y"]@html
      <js>java.ajax('/never') || "wrong##field"</js>''')!;
      expect(ready(), isFalse);
      doc.querySelector('div')!.innerHtml = '<p>正文加载中…</p>';
      expect(ready(), isFalse);
      doc.querySelector('div')!.innerHtml = '<p>清晨的第一班车。</p>';
      expect(ready(), isTrue);
    },
  );
  test(
    'a book title and a usable address must belong to the same search row',
    () {
      final doc = html.parse(
        '<div class="item"><a>春秋</a></div><div class="item"><a href="/other"></a></div>',
      );
      final ready = legadoWebReady(LegadoWebTarget.explore, {
        'searchList': '.item',
        'searchTitle': 'a@text',
        'searchLink': r'a@href##$##,{"webView":true}',
      }, doc)!;
      expect(ready(), isFalse);
      final anchor = doc.querySelector('a')!;
      anchor.attributes['href'] = 'javascript:void(0)';
      expect(ready(), isFalse);
      anchor.attributes['href'] = '/book';
      expect(ready(), isTrue);
      final catalog = legadoWebReady(LegadoWebTarget.catalog, {
        'chapters': '-a',
        'chapterTitle': 'text',
        'chapterUrl': 'href',
      }, doc)!;
      expect(catalog(), isTrue);
    },
  );
}

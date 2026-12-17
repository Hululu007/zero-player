import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_entities.dart';
import 'package:zero_player/features/books/data/legado/legado_html.dart';
import 'package:zero_player/features/books/data/legado/legado_rules.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_search.dart';

void main() {
  final source = parseBookSourceRecord({
    'bookSourceName': '字段与正文',
    'bookSourceUrl': 'https://novels.example.org/',
    'searchUrl': '/find?q={{key}}',
    'ruleSearch': {
      'bookList': r'$.items[*]',
      'name': r'$.title',
      'author': r'$.author',
      'bookUrl': r'$.url',
    },
    'ruleBookInfo': {'name': r'$.title', 'author': r'$.author'},
    'ruleContent': {'content': r'$.text'},
  });
  Future<LegadoPage> page(
    Map data, [
    LegadoOperation operation = LegadoOperation.content,
  ]) => runLegadoJob(
    LegadoJob(
      source,
      source.endpoint,
      operation,
      keepImages: true,
      input: jsonEncode(data),
    ),
    CancellationToken(),
  );

  test(
    'HTML4 character references require a semicolon and decode one layer',
    () {
      expect(
        unescapeLegadoHtml(
          '&lt;p&gt;&eacute;&Alpha;&rArr;&frac12;&euro;&OElig;&thetasym;',
        ),
        '<p>éΑ⇒½€Œϑ',
      );
      expect(
        unescapeLegadoHtml('&#x79CB;&#31179;&#X1F642;&amp;lt;'),
        '秋秋🙂&lt;',
      );
      const unknown =
          '&notfound;&copy=1&notebook=2&amp&bogus;&apos;&#x110000;&#xD800;';
      expect(unescapeLegadoHtml(unknown), unknown);
    },
  );

  test(
    'scalar unescaping runs after regex replacement and before a URL is resolved',
    () {
      final rules = LegadoRules(source, source.endpoint, '');
      const row = {'title': '甲&amp;乙', 'url': '/p?x=1&amp;notebook=42'};
      expect(rules.field(r'$.title##&amp;##和', row), '甲和乙');
      expect(rules.field(r'$.title', row), '甲&乙');
      expect(rules.field(r'$.title', row, stringList: true), '甲&amp;乙');
      expect(rules.field(r'$.url', row, single: true), '/p?x=1&notebook=42');
      const suffix = ',{"method":"POST","body":"q=a&amp;b"}';
      expect(
        legadoScalar('/p?a=1&amp;b=2$suffix', address: true),
        '/p?a=1&b=2$suffix',
      );
      for (final raw in [
        '/p&#44;{"method":"POST"}',
        '/p&#123;"method":"POST"}',
        '/p?x=&#123;&#123;key}}',
        '/p?x=&#10;extra',
      ]) {
        expect(legadoScalar(raw, address: true), raw);
      }
    },
  );

  test(
    'normalized names rank as exact hits and keep policy labels on the shelf',
    () async {
      final result = await page({
        'items': [
          {
            'title': '春&#x79cb; 作 者：首个原始标签',
            'author': '作 者 左丘明 著',
            'url': '/b?id=8&amp;lang=zh',
          },
          {'title': '著作的作者', 'author': '著名作者', 'url': '/b?id=9'},
        ],
      }, LegadoOperation.books);
      final hit = result.books.first;
      expect(hit.title, '春秋');
      expect(hit.author, '左丘明');
      expect(BookSearchQuery('春秋', BookSearchField.title).rank(hit), 0);
      expect(BookSearchQuery('左丘明', BookSearchField.author).rank(hit), 1);
      expect(hit.uri.queryParameters, {'id': '8', 'lang': 'zh'});
      expect(result.books.last.title, '著作的作者');
      expect(result.books.last.author, '著名作者');
      final detail = (await page({
        'title': '春秋 另一个原始标签 著',
        'author': '作者：左丘明',
      }, LegadoOperation.details)).books.single;
      final merged = hit.withDetails(detail, canRename: false);
      final saved = Book.fromJson(merged.toJson());
      expect(saved.id, hit.id);
      expect(saved.alternateLabels, contains('首个原始标签'));
      expect(saved.alternateLabels, contains('另一个原始标签'));
      expect(
        saved.withDetails(detail, canRename: false).alternateLabels,
        saved.alternateLabels,
      );
    },
  );

  test(
    'escaped image and code examples are text, never new network targets',
    () async {
      final article = await page({
        'text': r'段一\n&lt;img src=&quot;/not-real.png&quot;&gt;\r尾&#x1f642;',
      });
      expect(article.illustrations, isEmpty);
      expect(article.content, '段一\n\n<img src="/not-real.png">\n\n尾🙂');
      final markup = await page({
        'text':
            '<h5>小标题</h5>段&zwnj;一<hr>段&emsp;二<dl><dd>甲</dd><dd>乙</dd></dl><script>忽略</script>',
      });
      expect(markup.content, '小标题\n\n段一\n\n段 二\n\n甲\n\n乙');
    },
  );

  test(
    'responsive images keep one approved URL per tag and ignore data URL tails',
    () async {
      final result = await page({
        'text':
            '正文'
            '<img data-srcset="https://other.example/one 1x, /pic?a=1&amp;b=2 480w" src="/loading">'
            '<img data-srcset="data:image/png;base64,broken 1x" src="/fallback">'
            '<img srcset="/small 1x,/big 2x">'
            '<img data-srcset="/invalid 2x 3x, https://other.example/missing 1x">'
            '<img data-srcset="data:image/png;base64,tail">',
      });
      expect(result.illustrations, [
        source.endpoint.resolve('/pic?a=1&b=2'),
        source.endpoint.resolve('/fallback'),
        source.endpoint.resolve('/small'),
      ]);
      expect(result.content, contains('/pic?a=1&amp;b=2'));
      expect(result.content, isNot(contains('loading')));
    },
  );
}

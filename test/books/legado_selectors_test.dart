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

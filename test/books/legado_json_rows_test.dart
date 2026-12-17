import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_rules.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';

BookSource _source({
  String search = 'data||data.books',
  String chapters = 'data||data.list',
  String name = 'title',
  String url = r'/chapter/{{$.id}}',
}) => parseBookSourceRecord({
  'bookSourceName': '嵌套目录',
  'bookSourceUrl': 'https://catalogue.fixture.example',
  'searchUrl': '/find?q={{key}}',
  'exploreUrl': '新书::/new',
  'ruleSearch': {
    'bookList': search,
    'name': 'title',
    'author': 'author',
    'bookUrl': r'/api/book/{$.bookId}',
  },
  'ruleExplore': {
    'bookList': 'data||data.items',
    'name': 'bookName',
    'bookUrl': r'/pc/book/{$.bookId}/catalog',
  },
  'ruleBookInfo': {'init': r'$.data', 'name': 'title'},
  'ruleToc': {'chapterList': chapters, 'chapterName': name, 'chapterUrl': url},
  'ruleContent': {'content': 'body'},
});

Future<LegadoPage> _parse(
  BookSource s,
  LegadoOperation op,
  Object json, {
  bool discovery = false,
}) => runLegadoJob(
  LegadoJob(
    s,
    s.endpoint.resolve('/page'),
    op,
    input: jsonEncode(json),
    discovery: discovery,
  ),
  CancellationToken(),
);

void main() {
  test(
    'search only uses an array as a list, never the outer metadata',
    () async {
      final s = _source();
      const books = [
        {'title': '山川', 'author': '小林', 'bookId': 42},
        {'title': '春秋', 'author': '小田', 'bookId': 81},
      ];
      for (final data in [
        books,
        {'books': books, 'title': '热搜', 'bookId': 1},
      ]) {
        final result = await _parse(s, LegadoOperation.books, {'data': data});
        expect(result.books.map((b) => b.title), ['山川', '春秋']);
        expect(result.books.map((b) => b.uri.path), [
          '/api/book/42',
          '/api/book/81',
        ]);
      }
      final info = await _parse(s, LegadoOperation.details, {
        'data': books.first,
      });
      expect(info.books.single.title, '山川');
    },
  );

  test(
    'discovery changes from data to data.items without losing records',
    () async {
      final result = await _parse(_source(), LegadoOperation.books, {
        'data': {
          'items': [
            {'bookName': '春秋', 'bookId': 301},
          ],
        },
      }, discovery: true);
      expect(result.books.single.uri.path, '/pc/book/301/catalog');
    },
  );

  test(
    'an error string or object cannot hide an alternate chapter array',
    () async {
      final s = _source(chapters: r'$.data||$.data.list||$.alternate');
      for (final data in [
        'error',
        false,
        37,
        {'title': '目录', 'id': 0},
        [],
      ]) {
        final result = await _parse(s, LegadoOperation.toc, {
          'data': data,
          'alternate': [
            {'title': '第一章', 'id': 7},
          ],
        });
        expect(result.chapters.map((c) => c.uri.path), ['/chapter/7']);
      }
    },
  );

  test(
    'wildcards and recursive paths keep a nested array as one chapter row',
    () async {
      for (final path in [
        r'$.rows',
        r'$.rows[*]',
        r'$..rows[*]',
        r'$.rows[0:2]',
      ]) {
        final s = _source(chapters: path, name: r'$[0]', url: r'$[1]');
        final result = await _parse(s, LegadoOperation.toc, {
          'rows': [
            ['初见', '/c/1'],
            ['重逢', '/c/2'],
          ],
        });
        expect(result.chapters.map((c) => c.title), ['初见', '重逢'], reason: path);
        expect(result.chapters.map((c) => c.uri.path), [
          '/c/1',
          '/c/2',
        ], reason: path);
      }
    },
  );

  test(
    'combined JSON lists skip metadata but keep wildcard singleton rows',
    () {
      final s = _source();
      final r = LegadoRules(
        s,
        s.endpoint,
        '{"info":{"title":"不参与"},"a":[1],"b":[2,3],"c":[[4]]}',
      );
      expect(r.elements('info&&a&&b', r.root), [1, 2, 3]);
      expect(r.elements(r'$.a[*]||$.b', r.root), [1]);
      expect(r.elements(r'$.a[0]||$.b', r.root), [2, 3]);
      expect(r.elements(r'$.c[*]', r.root), [
        [4],
      ]);
      expect(r.field(r'$.c[*]', r.root), '[4]');
      expect(r.field(r'$.c[*][*]', r.root), '4');
      expect(r.field('info.title', r.root), '不参与');
    },
  );

  test(
    'path functions run on each group before object or field conversion',
    () {
      final s = _source();
      final r = LegadoRules(
        s,
        s.endpoint,
        '{"groups":[{"parts":[1,2]},{"parts":[3]}]}',
      );
      expect(r.field(r'$.groups[*].parts.length()', r.root), '2\n1');
      expect(r.field(r'$.groups[*].parts.first()', r.root), '1\n3');
      expect(r.field(r'$..parts.last()', r.root), '2\n3');
      expect(r.field(r'$.groups[0].parts.size()', r.root), '2');
      expect(r.detailScope(r'$.groups[*].parts.first()', r.root), [1, 3]);
      expect(r.detailScope(r'$.groups[0].parts.first()', r.root), 1);
    },
  );

  test(
    'terminal property selections preserve one map per book or chapter',
    () async {
      final s = _source(
        search: r"$.data[*]['bookId','title']",
        chapters: r"$..['title','id']",
      );
      final page = await _parse(s, LegadoOperation.books, {
        'data': [
          {'bookId': 81, 'title': '春秋', 'author': '不选取'},
          {'title': '山川', 'bookId': 42, 'author': '不选取'},
        ],
      });
      expect(page.books.map((b) => b.title), ['春秋', '山川']);
      expect(page.books.map((b) => b.author), ['', '']);
      expect(page.books.map((b) => b.uri.path), [
        '/api/book/81',
        '/api/book/42',
      ]);
      final chapters = await _parse(s, LegadoOperation.toc, {
        'title': '目录',
        'items': [
          {'title': '起', 'id': 3},
          {'id': 7},
          {
            'sections': [
              {'id': 9, 'title': '落'},
            ],
          },
        ],
      });
      expect(chapters.chapters.map((c) => c.uri.path), [
        '/chapter/3',
        '/chapter/9',
      ]);
    },
  );

  test(
    'quoted commas, explicit nulls and missing fields in JSON projections',
    () {
      final source = _source();
      final rules = LegadoRules(
        source,
        source.endpoint,
        '{"info":{"id":6,"a,b":"江","meta[1]":"水","empty":null}}',
      );
      const path = r'''$.info["meta[1]","a,b","empty","missing"]''';
      expect(rules.detailScope(path, rules.root), {
        'meta[1]': '水',
        'a,b': '江',
        'empty': null,
      });
      expect(
        rules.field(path, rules.root),
        '{"meta[1]":"水","a,b":"江","empty":null}',
      );
      expect(rules.elements(path, rules.root), isEmpty);
      expect(rules.field(r"$.info['a,b']", rules.root), '江');
    },
  );

  _jsonFilterCases();
}

void _jsonFilterCases() {
  test(
    'search filters check the book object itself or each array row',
    () async {
      final s = _source(
        search: r'@JSon:$.*[?(@.novelName)]&&$.*[?(@.novelname)]',
      );
      final page = await _parse(s, LegadoOperation.books, {
        'exact': {
          'novelName': '春秋',
          'title': '春秋',
          'bookId': 1,
          'suggested': {'novelName': '旁支', 'title': '旁支', 'bookId': 9},
        },
        'other': [
          {'title': '缺少属性', 'bookId': 8},
          {'novelname': '战国', 'title': '战国', 'bookId': 2},
        ],
        'status': 1,
      });
      expect(page.books.map((b) => b.title), ['春秋', '战国']);
      expect(page.books.map((b) => b.uri.path), ['/api/book/1', '/api/book/2']);
    },
  );

  test(
    'recursive filters visit the root and descend in document order',
    () async {
      final s = _source(chapters: r'$..[?(@.hasContent)]');
      final page = await _parse(s, LegadoOperation.toc, {
        'id': 1,
        'title': '序',
        'hasContent': false,
        'parts': [
          {
            'id': 2,
            'title': '前篇',
            'hasContent': 0,
            'chapters': [
              {'id': 3, 'title': '附录', 'hasContent': null},
            ],
          },
          {'title': '分卷'},
          {'id': 4, 'title': '后篇', 'hasContent': 1},
        ],
      });
      expect(page.chapters.map((c) => c.uri.path), [
        '/chapter/1',
        '/chapter/2',
        '/chapter/3',
        '/chapter/4',
      ]);
    },
  );

  test(
    'chapter flags distinguish numeric, text, boolean and missing values',
    () {
      final s = _source();
      final rules = LegadoRules(
        s,
        s.endpoint,
        jsonEncode({
          'data': [
            {'hasContent': '1', 'content': '甲'},
            {'hasContent': 1, 'content': '乙'},
            {'hasContent': true, 'content': '丙'},
            {'hasContent': 0, 'content': '丁'},
            {'content': '缺失'},
            {'hasContent': null, 'content': '空'},
          ],
        }),
      );
      List<Object?> select(String predicate) =>
          rules.elements('data[?($predicate)].content', rules.root);
      expect(select('@.hasContent==1'), ['甲', '乙']);
      expect(select('@.hasContent===1'), ['乙']);
      expect(select("@.hasContent=='01'"), ['乙']);
      expect(select('@.hasContent > 0'), ['乙']);
      expect(select('@.hasContent == false'), isEmpty);
      expect(select('@.hasContent == null'), ['空']);
      expect(select('!@.hasContent'), ['缺失']);
      expect(select('@.hasContent != 1'), ['丙', '丁', '缺失', '空']);
      expect(select('@.hasContent !== 1'), ['甲', '丙', '丁', '缺失', '空']);
    },
  );

  test(
    'compound filters preserve the document root, quoted keys and row boundaries',
    () {
      final s = _source();
      final rules = LegadoRules(
        s,
        s.endpoint,
        jsonEncode({
          'min': 2,
          'group': {
            'id': 2,
            'kind': 'book',
            'a.b': 'A||B',
            'items': [
              {'name': '第一章', 'id': 2, 'hidden': false},
              {'name': '第二章', 'id': 3},
              {'name': '其他', 'id': 1},
            ],
          },
        }),
      );
      const path =
          r"""$.group[?(@['a.b']=='A||B' && (@.kind=='book'|| @.kind=='album'))][?(@.id==2)].items[?(@.id >= $.min && (!@.hidden || @.hidden==false))]['name','id']""";
      expect(rules.elements(path, rules.root), [
        {'name': '第一章', 'id': 2},
        {'name': '第二章', 'id': 3},
      ]);
      expect(
        rules.elements(
          r'$.group[?(@.nothing)]||$.group.items[*].id',
          rules.root,
        ),
        [2, 3, 1],
      );
      // Filters do not change bare object paths into implicit lists.
      expect(rules.elements('group', rules.root), isEmpty);
    },
  );

  test('an omitted root can introduce recursive book and chapter filters', () {
    final s = _source();
    final r = LegadoRules(
      s,
      s.endpoint,
      jsonEncode({
        'items': [
          {'title': '第一章', 'id': 1},
          {'title': '第二章', 'id': 2},
        ],
      }),
    );
    expect(r.elements('.[?(@.title)].id', r.root), [1, 2]);
    expect(r.elements(r'$.[?(@.title)].id', r.root), isEmpty);
    expect(r.elements(r'$..[?(@.id != 0)].id', r.root), isEmpty);
    expect(r.elements(r'$..[?(@.id && @.id != 0)].id', r.root), [1, 2]);
    expect(r.elements(r'$..[?(@.id == 1)].title', r.root), ['第一章']);
  });

  test(
    'full match regular expressions and literal arrays filter the selected rows',
    () {
      final source = _source();
      final rules = LegadoRules(
        source,
        source.endpoint,
        jsonEncode({
          'items': [
            {
              'id': 1,
              'title': 'Book/one',
              'tags': ['x', 'y'],
              'meta': {'a': true},
            },
            {'id': 2, 'title': 'One', 'tags': [], 'meta': {}},
            {
              'id': 3,
              'title': 'two',
              'tags': ['z'],
            },
            {'id': 4, 'tags': {}},
          ],
          'allowed': ['y', 'z'],
          'wanted': [1, '2'],
        }),
      );
      List<Object?> ids(String filter) =>
          rules.elements('items[?($filter)].id', rules.root);
      expect(ids(r'@.title =~ /book\/one/i'), [1]);
      expect(ids(r'@.title =~ /one/i'), [2]);
      expect(
        rules.elements(
          r'''items[?(@.title =~ /[^']+x/)].id||wanted''',
          rules.root,
        ),
        [1, '2'],
      );
      expect(ids(r'@.tags =~ /(x|z)/'), [1, 3]);
      expect(ids(r"@.tags anyof $.allowed && @.id in $.wanted"), [1]);
      expect(ids('@.id nin [1,3]'), [2, 4]);
      expect(ids(r"@.title contains 'oo' && @.tags contains 'x'"), [1]);
      expect(ids(r"@.tags subsetof ['x','y']"), [1, 2]);
      expect(ids(r"@.tags noneof ['x']"), [2, 3]);
      expect(ids(r"@.tags == ['x','y']"), [1]);
      expect(ids(r"@.meta == {'a':true}"), [1]);
      expect(ids('@.tags size 1'), [3]);
      expect(ids('@.tags.length() == 2'), [1]);
      expect(ids('@.tags empty true'), [2]);
      expect(ids('@.tags empty false'), [1, 3]);
      expect(ids(r"@.tags all ['x']"), isEmpty);
      expect(
        rules.elements('items[?(@.tags empty true)].id||wanted', rules.root),
        [2],
      );
      expect(
        rules.elements(r'items[?(@.title =~ /[/)].id||wanted', rules.root),
        [1, '2'],
      );
    },
  );

  test(
    'document parameters are evaluated once per response and never shared',
    () {
      final source = _source();
      final rules = LegadoRules(source, source.endpoint, '{}', listLimit: 2);
      const selector = r'items[?(@.id in $.filter.ids && @.tags size 1)].id';
      const items = [
        {
          'id': 1,
          'tags': [1],
        },
        {
          'id': 2,
          'tags': [2],
        },
        {
          'id': 3,
          'tags': [3],
        },
      ];
      List<Object?> select(List<int> allowed) => rules.elements(selector, {
        'filter': {'ids': allowed},
        'items': items,
      });
      expect(select([1, 2, 3]), [1, 2]);
      expect(select([2, 3]), [2, 3]);
      expect(select([3]), [3]);
      expect(select([]), isEmpty);
    },
  );
}

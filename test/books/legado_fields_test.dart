import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/data/legado/legado_memory.dart';
import 'package:zero_player/features/books/data/legado/legado_rule_tokens.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';
import 'package:zero_player/features/books/data/legado/legado_rules.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';

void main() {
  final source = parseBookSourceRecord({
    'bookSourceName': '字段顺序',
    'bookSourceUrl': 'https://catalogue.fixture.example',
    'searchUrl': '/search?q={{key}}',
    'ruleSearch': {
      'bookList': r'$.rows',
      'name': r'$.name',
      'author': r'@put:{"id":"$.id"}$.by',
      'kind': r'{{book.author}}-{{$.kind}}',
      'intro': r"{{book.name}}{{'\n'+'篇'}}{{book.kind}}",
      'bookUrl': r'/@get:{bookName}/{{book.kind}}/@get:{id}',
    },
    'ruleToc': {
      'chapterList': 'li',
      'chapterName': 'a@text',
      'chapterUrl': '/chapters/{{chapter.title}}',
      'updateTime': '{{chapter.url}}-@get:{title}',
    },
    'ruleContent': {'content': 'p@text'},
  });
  test(
    'field templates resolve ordered values and reset for each book',
    () async {
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.books,
          input:
              '{"rows":[{"name":"a","by":"x","kind":"A","id":17},{"name":"b","kind":"B","id":18}]}',
        ),
        CancellationToken(),
      );
      expect(page.books.map((b) => b.uri.path), ['/a/x-A/17', '/b/-B/18']);
      expect(page.books.first.variables, {'id': '17'});
      expect(page.books.last.variables, {'id': '18'});
      expect(page.books.first.description, contains('篇x-A'));
      final toc = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.toc,
          input: '<li><a>a</a></li><li><a>b</a></li>',
          book: page.books.first,
        ),
        CancellationToken(),
      );
      expect(toc.chapters.map((c) => c.uri.path), [
        '/chapters/a',
        '/chapters/b',
      ]);
      expect(
        toc.chapters.last.updatedLabel,
        'https://catalogue.fixture.example/chapters/b-b',
      );
      expect(toc.chapters.last.variables, isEmpty);
    },
  );

  test(
    'template values stay data even when they look like variables or rules',
    () {
      final rules = LegadoRules(
        source,
        source.endpoint,
        '{"name":"@get:{id}","suffix":"##.+##"}',
        variables: {'id': 'hidden'},
      );
      expect(
        rules.field(r'{{$.name}}/{{$.suffix}}/@get:{id}', rules.root),
        '@get:{id}/##.+##/hidden',
      );
      expect(
        rules.field(r'''{{"a\\b"+'c\\d'}}{{'\n'}}{{'\u6587'}}''', rules.root),
        'a\\bc\\d\n文',
      );
      expect(
        rules.field(r"<js>'2'</js>/{{result}}/{{$.name}}", rules.root),
        '/2/@get:{id}',
      );
      expect(
        () => rules.field('{{key}}' * 129, rules.root),
        throwsFormatException,
      );
    },
  );

  test(
    'only reviewed same-site visible neighbours are available to a navigation rule',
    () {
      final guarded = parseBookSourceRecord({
        'bookSourceName': '相邻章节',
        'bookSourceUrl': 'https://catalogue.fixture.example',
        'searchUrl': '/search?q={{key}}',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleContent': {
          'content': 'p@text',
          'nextContentUrl': '@js:nextChapterUrl',
        },
      });
      expect(source.needsScriptReview, isFalse);
      expect(guarded.needsScriptReview, isTrue);
      expect(bookScriptApprovalKey(guarded), startsWith('navigation-v1:'));
      final memory = LegadoMemory();
      final state = memory.forSource(guarded, (1, 1));
      final root = guarded.endpoint;
      final book = Book(
        guarded.id,
        BookKind.text,
        '书名',
        '',
        root.resolve('/book'),
      );
      final chapters = withChapterBoundaries([
        BookChapter('第一章', root.resolve('/1')),
        BookChapter('第二章', root.resolve('/2')),
        BookChapter('带参数', root.resolve('/3?q=value')),
        BookChapter('站外', Uri.parse('https://other.example/4')),
        BookChapter('带请求', root.resolve('/5'), request: 'form'),
      ]);
      state.directory(book, root.resolve('/toc'));
      state.visible(book, chapters);
      final first = BookChapter.fromJson(chapters.first.toJson());
      expect(state.navigation(book, first).next, root.resolve('/2'));
      expect(state.navigation(book, first).toc, root.resolve('/toc'));
      expect(
        state.navigation(book, first.forDownload(next: chapters.last.id)).next,
        isNull,
      );
      for (final item in chapters.skip(1)) {
        expect(state.navigation(book, item).next, isNull);
      }
      state.visible(book, [first, ...chapters.skip(2)]);
      expect(state.navigation(book, first).next, isNull);
      final wrapped = withChapterBoundaries([
        for (final path in ['/one', '/two', '/last'])
          BookChapter(path, root.resolve(path)),
      ], stopAtFirst: true);
      state.visible(book, wrapped);
      expect(state.navigation(book, wrapped.last).next, wrapped.first.uri);
      state.visible(book, wrapped.skip(1).toList());
      expect(state.navigation(book, wrapped.last).next, isNull);
      final protected = withChapterBoundaries([
        BookChapter('私有参数', root.resolve('/one?q=x')),
        wrapped.last,
      ], stopAtFirst: true);
      state.visible(book, protected);
      expect(state.navigation(book, protected.last).next, isNull);
      state.directory(book, root.resolve('/toc?q=value'));
      expect(state.navigation(book, first).toc, isNull);
      state.visible(book, chapters);
      expect(
        memory.forSource(guarded, (1, 2)).navigation(book, first).next,
        isNull,
      );
    },
  );

  test('long @put lists are transient, size bounded and replaceable', () {
    final pages = List.generate(260, (i) => '/catalog/long-address/$i');
    final rules = LegadoRules(
      source,
      source.endpoint,
      '<a href="/one">短</a><nav>${pages.map((p) => '<a href="$p">一页</a>').join()}</nav>'
      '<b>${'长' * (270 * 1024)}</b>',
    );
    rules.field(r'@put:{"导航":"nav a@href"}a.0@text', rules.root);
    expect(rules.catalogLinks('@get:{导航}', rules.root), pages);
    expect(rules.snapshot(), isEmpty);
    rules.field(r'@put:{"导航":"b@text"}a@text', rules.root);
    expect(
      () => rules.field(r'@put:{"其他":"b@text"}a@text', rules.root),
      throwsFormatException,
    );
    rules.field(r'@put:{"导航":"a.0@href","其他":"b@text"}a.0@text', rules.root);
    expect(rules.snapshot(), {'导航': '/one'});
  });

  test('legacy @put accepts bare selectors without relaxing request JSON', () {
    final rules = LegadoRules(
      source,
      source.endpoint,
      '{"novelId":12,"title":"原名","nested":{"Id":14},"word":"3.4万"}',
    );
    const fields =
        r'''@put:{'bid':$.novelid||$.novelId,nid:nested.Id,ns:'$.word##\\D',name:title}''';
    expect(rules.field(r'$.title' + fields, rules.root), '原名');
    expect(rules.snapshot(), {
      'bid': '12',
      'nid': '14',
      'ns': '34',
      'name': '原名',
    });
    expect(
      rules.field(r'/book/@get:{bid}/@get:{nid}', rules.root),
      '/book/12/14',
    );
    expect(
      legadoPutBindings(r'''{id:$.books[0].id, sel:"a[href='a,b']@text",}'''),
      {'id': r'$.books[0].id', 'sel': "a[href='a,b']@text"},
    );
    expect(legadoPutBindings('{a:"h1@text"\nb:"a@href"}'), {
      'a': 'h1@text',
      'b': 'a@href',
    });
    expect(legadoPutBindings('{a:"title",/* legacy */b:"author"}'), {
      'a': 'title',
      'b': 'author',
    });
    expect(() => decodeLegadoJson(r'{bid:$.Id}'), throwsFormatException);
    for (final malformed in [
      '{a:true}',
      '{b:1}',
      '{c:java.ajax()}',
      '{d:x,,e:q}',
      '{missing}',
    ]) {
      expect(
        () => legadoPutBindings(malformed),
        throwsFormatException,
        reason: malformed,
      );
    }
    expect(
      () => legadoPutBindings(
        '{${List.generate(33, (i) => 'k$i:title').join(',')}}',
      ),
      throwsFormatException,
    );
  });

  test(
    'chapter fallback works for templates and survives save and download copies',
    () {
      final book = Book(
        source.id,
        BookKind.text,
        '书名',
        '作者',
        source.endpoint,
        variables: const {'id': 'book', 'path': 'original'},
      );
      final original = BookChapter(
        '正文',
        source.endpoint.resolve('/read'),
        variables: const {'id': 'chapter', 'path': ''},
        catalogVariables: const {
          'id': 'catalog',
          'path': 'second',
          'page': '2',
        },
      );
      final chapter = BookChapter.fromJson(
        original.forDownload(position: 2).withContentTitle('正文标题').toJson(),
      );
      expect(chapter.variables, {
        'id': 'chapter',
        'path': 'second',
        'page': '2',
      });
      expect(chapter.chapterVariables, {'id': 'chapter', 'path': ''});
      expect(chapter.catalogVariables, original.catalogVariables);
      final rules = LegadoRules(
        source,
        chapter.uri,
        '<p>正文</p>',
        book: book,
        chapter: chapter,
      );
      expect(
        rules.field('@get:{id}/@get:{path}/@get:{page}', rules.root),
        'chapter/second/2',
      );
      expect(
        rules.field(r'@put:{"id":"#absent@text"}@get:{id}', rules.root),
        'catalog',
      );
      expect(rules.snapshot()['id'], '');
      expect(rules.catalogSnapshot()['id'], 'catalog');
      expect(original.chapterVariables['id'], 'chapter');
      expect(book.variables['id'], 'book');
    },
  );

  test(
    'legacy chapter records work and both variable scopes share the size limit',
    () {
      final legacy = BookChapter.fromJson({
        'title': '正文',
        'url': source.endpoint.toString(),
        'variables': {'id': 'original'},
      });
      expect(legacy.toJson().containsKey('catalogVariables'), isFalse);
      expect(legacy.chapterVariables, {'id': 'original'});
      final saved = BookChapter.fromJson({
        ...legacy.toJson(),
        'variables': {'id': 'chapter', 'cookie': 'dropped'},
        'catalogVariables': {'region': 'north', 'token': 'dropped'},
      });
      expect(saved.variables, {'id': 'chapter', 'region': 'north'});
      expect(saved.toJson()['catalogVariables'], {'region': 'north'});
      expect(
        () => BookChapter.fromJson({
          ...legacy.toJson(),
          'variables': {'id': 'A' * 4095},
          'catalogVariables': {'edition': 'B' * 4095},
        }),
        throwsFormatException,
      );
      expect(
        () => BookChapter.fromJson({
          ...legacy.toJson(),
          'catalogVariables': {for (var i = 0; i < 64; i++) 'item$i': 'v'},
        }),
        throwsFormatException,
      );
    },
  );

  _catalogReferences(source.endpoint);
}

void _catalogReferences(Uri uri) {
  test('catalog references stay local to each reordered shelf window', () {
    const shared = {'group': '一卷'};
    final a = BookChapter('甲', uri.resolve('/a'), catalogVariables: shared);
    final b = BookChapter(
      '乙',
      uri.resolve('/b'),
      catalogVariables: shared,
      variables: const {'group': '乙'},
    );
    final c = BookChapter(
      '丙',
      uri.resolve('/c'),
      catalogVariables: const {'group': '二卷'},
    );
    final first = BookChapter.encodeCatalog([a, b, c]);
    expect(first[1]['catalogVariables'], 0);
    expect(b.toJson()['catalogVariables'], shared);
    final rows = BookChapter.decodeCatalog(first);
    final second = BookChapter.encodeCatalog(rows.reversed.toList());
    expect(second[1]['catalogVariables'], shared);
    expect(second.last['catalogVariables'], 1);
    expect(BookChapter.decodeCatalog(second).map((c) => c.variables['group']), [
      '二卷',
      '乙',
      '一卷',
    ]);
    expect(
      BookChapter.encodeCatalog([rows[1]]).single['catalogVariables'],
      shared,
    );
    final mixed = BookChapter.decodeCatalog([
      {
        ...first.first,
        'catalogVariables': {'token': '不应保留', 'group': '一卷'},
      },
      first[1],
    ]);
    expect(mixed[1].catalogVariables, shared);
    for (final broken in [-1, 1, 2, 100000]) {
      expect(
        () => BookChapter.decodeCatalog([
          first.first,
          {...first[1], 'catalogVariables': broken},
        ]),
        throwsFormatException,
      );
    }
    expect(
      () => BookChapter.decodeCatalog([
        ...first,
        {...first[1], 'catalogVariables': 1},
      ]),
      throwsFormatException,
    );
    expect(
      () => BookChapter.decodeCatalog([
        {
          ...first.first,
          'catalogVariables': {'k': 'a' * 4096},
        },
        {
          ...first[1],
          'variables': {'v': 'b' * 4096},
        },
      ]),
      throwsFormatException,
    );
  });
}

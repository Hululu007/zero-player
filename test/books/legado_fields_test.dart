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
}

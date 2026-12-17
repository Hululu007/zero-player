import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_import.dart';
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
}

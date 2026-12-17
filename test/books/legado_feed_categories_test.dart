import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/books_repository.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_search.dart';

import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/publication_catalogue_fixture.dart';
import '../../test_support/verified_temp_directory.dart';

const _feed = {
  'sourceName': '读书通讯',
  'sourceUrl': 'https://catalogue.fixture.example/home',
  'sortUrl': '新闻::/news?page={{page}}\n书评::/reviews?page={{page}}',
  'ruleArticles': r'-$.items',
  'ruleTitle': r'$.title',
  'ruleLink': r'$.url',
  'rulePubDate': r'$.date',
  'ruleDescription': r'$.desc',
  'ruleNextPage': 'PAGE',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'PAGE follows the selected category, reverses each page and stops at duplicates',
    () async {
      await _check(_feed, (repo, source, server, token) async {
        final choices = await repo.categories(BookKind.text, source.id, token);
        expect(choices.map((c) => c.title), ['新闻', '书评']);
        final reviews = choices.last;
        final found = await repo.find(
          BookKind.text,
          '',
          token,
          sourceId: source.id,
          category: reviews,
        );
        expect(found.failed, 0);
        final book = Book.fromJson(found.books.single.toJson());
        expect(book.category, '书评');
        expect(book.uri.path, '/reviews');
        final items = await repo.chapters(book, token);
        expect(items.map((e) => e.title), ['乙', '甲', '春游']);
        expect(items.last.updatedLabel, '周四');
        expect(server.pages('/reviews'), [1, 2, 3]);
        final item = BookChapter.fromJson(items.last.toJson());
        expect(item.updatedLabel, '周四');
        expect(item.body, isEmpty);
        expect(item.uri.hasFragment, isTrue);
        await repo.download(book, item, token);
        expect((await repo.offlineText(book, item, token)).body, '第三篇');
        expect(server.requests.map((u) => u.path), everyElement('/reviews'));
        final news = await repo.discover(
          BookKind.text,
          source.id,
          token,
          category: choices.first,
        );
        expect(news.books.single.id, isNot(book.id));
        expect((await repo.offlineText(book, item, token)).body, '第三篇');
      });
    },
  );

  test(
    'article title matches stay in the chosen category and respect field filters',
    () async {
      await _check(_feed, (repo, source, server, token) async {
        final category = (await repo.categories(
          BookKind.text,
          source.id,
          token,
        )).last;
        Future<List<Book>> search(BookSearchField field) async {
          final result = await repo.find(
            BookKind.text,
            '春游',
            token,
            sourceId: source.id,
            category: category,
            field: field,
          );
          expect(result.failed, 0);
          return result.books;
        }

        final book = (await search(BookSearchField.all)).single;
        expect(book.latestChapter, '春游');
        expect(book.updatedLabel, '周四');
        expect(await search(BookSearchField.title), isEmpty);
        expect(server.pages('/reviews'), [1, 2, 3]);
        expect(server.requests.map((u) => u.path), everyElement('/reviews'));
      });
    },
  );

  test(
    'filtered feed categories cannot be opened via stored books or next links',
    () async {
      await _check(
        {
          ..._feed,
          'sortUrl': '书评::/reviews?page={{page}}\n成人::/private?page={{page}}',
          'ruleNextPage': r'$.next',
        },
        (repo, source, server, token) async {
          final allowed = await repo.categories(
            BookKind.text,
            source.id,
            token,
          );
          expect(allowed.map((c) => c.title), ['书评']);
          final old = Book(
            source.id,
            BookKind.text,
            '旧记录',
            '',
            source.endpoint.resolve('/private?page=2'),
          );
          expect(repo.bookAllowed(old), isFalse);
          final listing = await repo.discover(BookKind.text, source.id, token);
          await expectLater(
            repo.chapters(listing.books.single, token),
            throwsA(isA<ContentBlocked>()),
          );
          expect(server.pages('/reviews'), [1]);
          expect(server.requests.map((u) => u.path), everyElement('/reviews'));
        },
      );
    },
  );

  test(
    'Atom without custom article rules keeps category, published date and body across storage',
    () async {
      await _check(
        {
          'sourceName': '文集',
          'sourceUrl': _feed['sourceUrl']!,
          'sortUrl': '短篇::/atom',
        },
        (repo, source, server, token) async {
          final found = await repo.find(
            BookKind.text,
            '',
            token,
            sourceId: source.id,
          );
          expect(found.failed, 0);
          final book = Book.fromJson(found.books.single.toJson());
          expect(book.uri.path, '/atom');
          expect(book.category, '短篇');
          final article = BookChapter.fromJson(
            (await repo.chapters(book, token)).single.toJson(),
          );
          expect(article.updatedLabel, '2026-12-01');
          await repo.download(book, article, token);
          expect((await repo.offlineText(book, article, token)).body, '山间来信');
          expect(server.requests.map((u) => u.path), everyElement('/atom'));
        },
      );
    },
  );
}

class _TestNetwork extends HttpOverrides {}

Future<void> _check(
  Map<String, String> data,
  Future<void> Function(
    BooksRepository,
    BookSource,
    PublicationCatalogueFixture,
    CancellationToken,
  )
  check,
) async {
  final root = await VerifiedTempDirectory.create('legado-categories-');
  try {
    await HttpOverrides.runWithHttpOverrides(
      () => withPublicationCatalogue((server) async {
        final services = AppServices.scoped(
          root.directory,
          AppDatabase.memory(),
        );
        try {
          await services.settings.load();
          await services.supervision.load();
          final source = parseBookSourceRecord(data);
          final repo = services.books;
          await repo.importSources([source]);
          await repo.saveSource(source, {'enabled': true});
          await check(repo, source, server, CancellationToken());
        } finally {
          await services.close();
        }
      }, respond: _respond),
      _TestNetwork(),
    );
  } finally {
    await root.delete();
  }
}

Future<void> _respond(HttpRequest request) async {
  final response = request.response;
  if (request.uri.path == '/atom') {
    response.headers.contentType = ContentType(
      'application',
      'atom+xml',
      charset: 'utf-8',
    );
    response.write(
      '<feed xmlns="http://www.w3.org/2005/Atom"><title>山林</title>'
      '<entry><id>post1</id><title>信</title><content>山间来信</content>'
      '<published>2026-12-01</published><updated>2026-12-03</updated></entry></feed>',
    );
  } else if (request.uri.path == '/reviews') {
    response.headers.contentType = ContentType.json;
    response.write(
      jsonEncode({
        'next': '/private?page=2',
        'items': request.uri.queryParameters['page'] == '1'
            ? [
                {'title': '甲', 'desc': '第一篇'},
                {'title': '乙', 'url': '/post/2', 'desc': '第二篇'},
                {
                  'title': '外链',
                  'url': 'https://other.example/archive',
                  'desc': '不应加载',
                },
              ]
            : [
                {'title': '春游', 'desc': '第三篇', 'date': '周四'},
              ],
      }),
    );
  } else {
    response.statusCode = HttpStatus.notFound;
  }
  await response.close();
}

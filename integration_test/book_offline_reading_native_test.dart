import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_catalog_rebuild.dart';
import 'package:zero_player/features/books/presentation/book_detail_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';

import '../test_support/book_editions_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'single download, cancel removal, resume and cross an offline gap',
    (tester) async {
      final f = await BookEditionsFixture.create(serveTargetChapters: true);
      addTearDown(f.close);
      final books = f.services.books;
      final store = books.store;
      final book = f.book;
      final all = await books.chapters(book, CancellationToken());
      await store.saveBook(
        book,
        chapters: all.skip(1).toList(),
        favorite: true,
      );
      final key = 'books_shelf:${book.id}';
      await store.write(key, {
        ...await store.read(key) as Map,
        'catalogOmitted': 1,
      });
      Future<void> waitFor(Finder finder) async {
        for (var i = 0; i < 150 && finder.evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(
          finder,
          findsWidgets,
          reason: tester
              .widgetList<Text>(find.byType(Text))
              .map((t) => t.data)
              .join(' '),
        );
        await tester.pump(const Duration(milliseconds: 350));
      }

      Future<void> tap(Finder finder) async {
        await waitFor(finder);
        await tester.ensureVisible(finder.first);
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(finder.first);
        await tester.pump(const Duration(milliseconds: 400));
      }

      Future<void> detail() async {
        await tester.pumpWidget(
          MaterialApp(
            home: BookDetailPage(services: f.services, initial: book),
          ),
        );
        await waitFor(find.text('仅离线'));
        await tester.pumpAndSettle();
      }

      await detail();
      await tap(
        find.descendant(
          of: find.widgetWithText(ListTile, all[1].title),
          matching: find.byTooltip('下载章节'),
        ),
      );
      await waitFor(find.byTooltip('管理离线章节'));
      expect(f.targetAttempts, {1: 1});
      await tap(find.byTooltip('管理离线章节'));
      await tap(find.text('取消'));
      expect(await store.savedText(book), {all[1].id});
      await tester.pumpWidget(const SizedBox.shrink());
      await store.saveReadingPosition(book, all[1], .65, null);
      await BookCatalogRebuild(books).rebuild(
        (await store.entry(book))!,
        [defaultChapterRule],
        CancellationToken(),
        available: () => true,
      );
      await detail();
      await waitFor(find.textContaining('65%'));
      final before = List.of(f.http.requests);
      await tap(find.text('仅离线'));
      await tap(find.byTooltip('继续阅读'));
      final viewport = find.byType(ReaderViewport);
      await waitFor(viewport);
      expect(tester.widget<ReaderViewport>(viewport).text, contains('替代渠道的正文'));
      Navigator.of(tester.element(viewport)).pop();
      await tester.pumpAndSettle();
      await waitFor(find.textContaining('65%'));
      await tap(find.text('原目录'));
      await tap(find.byTooltip('继续阅读'));
      await waitFor(viewport);
      await tester.tapAt(tester.getCenter(viewport));
      await tap(find.byTooltip('下一章'));
      await waitFor(find.textContaining('本章没有离线正文'));
      expect(f.http.requests, before);
      expect((await store.entry(book))!.last, all[1].id);
      expect((await store.entry(book))!.position, .65);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

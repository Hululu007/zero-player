import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';

import '../../test_support/book_editions_fixture.dart';

void main() {
  testWidgets('paged reader goes back immediately with prefetch disabled', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(() async {
      final f = await BookEditionsFixture.create(
        serveTargetChapters: true,
        targetChapterCount: 2,
      );
      final books = f.services.books;
      await books.store.write(
        'books_reader_preferences',
        const ReaderPreferences(
          mode: ReaderTurnMode.slide,
          preloadChapters: 0,
        ).toJson(),
      );
      final chapters = await books.chapters(f.book, CancellationToken());
      await books.readText(f.book, chapters.first, CancellationToken());
      return (f, chapters);
    }))!;
    final (f, chapters) = fixture;
    addTearDown(() => tester.runAsync(f.close));
    await tester.pumpWidget(
      MaterialApp(
        home: BookReaderPage(
          repository: f.services.books,
          book: f.book,
          chapters: chapters,
          initial: chapters.last,
        ),
      ),
    );
    final view = find.byType(ReaderViewport);
    for (var i = 0; i < 150; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (view.evaluate().isNotEmpty &&
          tester.widget<ReaderViewport>(view).previous != null) {
        break;
      }
    }
    expect(tester.widget<ReaderViewport>(view).previous, isNotNull);
    for (final direction in [-1, 1, -1]) {
      tester.state<ReaderViewportState>(view).turn(direction, immediate: true);
      await tester.pump();
      expect(
        tester.widget<ReaderViewport>(view).text,
        startsWith(direction < 0 ? chapters.first.title : chapters.last.title),
      );
      await tester.pumpAndSettle();
    }
    expect(f.targetAttempts, {0: 1, 1: 1});
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'online scroll joins chapters and returns without fetching again',
    (tester) async {
      final fixture = (await tester.runAsync(() async {
        final f = await BookEditionsFixture.create(
          serveTargetChapters: true,
          targetChapterCount: 2,
        );
        f.chapterBody = '正文段落，读到这里继续下一章。' * 160;
        await f.services.books.store.write(
          'books_reader_preferences',
          const ReaderPreferences(
            mode: ReaderTurnMode.scroll,
            preloadUnmeteredOnly: false,
          ).toJson(),
        );
        final chapters = await f.services.books.chapters(
          f.book,
          CancellationToken(),
        );
        return (f, chapters);
      }))!;
      final (f, chapters) = fixture;
      addTearDown(() => tester.runAsync(f.close));
      await tester.pumpWidget(
        MaterialApp(
          home: BookReaderPage(
            repository: f.services.books,
            book: f.book,
            chapters: chapters,
            initial: chapters.first,
          ),
        ),
      );
      final view = find.byType(ReaderViewport);
      ReaderViewport viewport() => tester.widget<ReaderViewport>(view);
      for (var i = 0; i < 150; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
        if (view.evaluate().isNotEmpty && viewport().next != null) break;
      }
      await tester.pumpAndSettle();
      expect(viewport().next, isNotNull);
      ScrollController controller() => tester
          .widget<CustomScrollView>(
            find.descendant(of: view, matching: find.byType(CustomScrollView)),
          )
          .controller!;
      final scroll = controller();
      tester.state<ReaderViewportState>(view).jump(1);
      await tester.pumpAndSettle();
      final height = scroll.offset + scroll.position.viewportDimension;
      scroll.jumpTo(height - 180);
      await tester.pumpAndSettle();
      expect(viewport().text, startsWith(chapters.first.title));
      expect(
        find
            .textContaining(chapters.last.title, findRichText: true)
            .hitTestable(at: const Alignment(0, -.9)),
        findsWidgets,
      );
      scroll.jumpTo(height + 60);
      await tester.pumpAndSettle();
      expect(viewport().text, startsWith(chapters.last.title));
      expect(controller().offset, closeTo(60, 1));
      controller().jumpTo(-140);
      await tester.pumpAndSettle();
      expect(viewport().text, startsWith(chapters.first.title));
      expect(controller().offset, closeTo(height - 140, 1));
      expect(f.targetAttempts, {0: 1, 1: 1});
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}

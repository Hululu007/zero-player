import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_catalog_rebuild.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_download_plan.dart';
import 'package:zero_player/features/books/presentation/book_detail_page.dart';

import 'package:zero_player/features/books/presentation/reader_pagination.dart';

import '../../test_support/book_editions_fixture.dart';

Future<void> until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 200 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 40));
  }
  expect(
    ready(),
    isTrue,
    reason: tester
        .widgetList<Text>(find.byType(Text))
        .map((e) => e.data)
        .join(' '),
  );
}

Future<void> tap(WidgetTester tester, Finder finder) async {
  await until(tester, () => finder.evaluate().isNotEmpty);
  await tester.ensureVisible(finder.first);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.tap(finder.first);
  await tester.pump(const Duration(milliseconds: 350));
}

Future<BookEditionsFixture> detail(
  WidgetTester tester,
  Future<void> Function(BookEditionsFixture, List<BookChapter>) setup,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 800);
  addTearDown(tester.view.reset);
  final f = (await tester.runAsync(() async {
    final f = await BookEditionsFixture.create(serveTargetChapters: true);
    addTearDown(() => tester.runAsync(f.close));
    final all = await f.services.books.chapters(f.book, CancellationToken());
    await setup(f, all);
    return f;
  }))!;
  await tester.pumpWidget(
    MaterialApp(
      home: BookDetailPage(services: f.services, initial: f.book),
    ),
  );
  await until(
    tester,
    () =>
        find.text('仅离线').evaluate().isNotEmpty &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty,
  );
  await tester.pump(const Duration(milliseconds: 500));
  return f;
}

// Keep pumping while a reader write queued on the widget clock finishes.
Future<BookShelfEntry> shelf(WidgetTester tester, BookEditionsFixture f) async {
  BookShelfEntry? current;
  final read = f.services.books.store
      .entry(f.book)
      .then((entry) => current = entry);
  await until(tester, () => current != null);
  await read;
  return current!;
}

void main() {
  testWidgets(
    'opening a split chapter persists its original chapter and offset',
    (tester) async {
      const body = '前言内容。\n第1章 拆分标题\n这是第二段。';
      final f = await detail(tester, (f, all) async {
        final books = f.services.books;
        await books.store.saveBook(f.book, chapters: all, favorite: true);
        await books.store.saveText(f.book, all.first, body);
        await BookCatalogRebuild(books).rebuild(
          (await books.store.entry(f.book))!,
          [defaultChapterRule],
          CancellationToken(),
          available: () => true,
        );
      });
      await tap(tester, find.widgetWithText(ListTile, '第1章 拆分标题'));
      final viewport = find.byType(ReaderViewport);
      await until(tester, () => viewport.evaluate().isNotEmpty);
      await tester.pump(const Duration(seconds: 4));
      final entry = await shelf(tester, f);
      expect(entry.last, entry.chapters.first.id);
      expect(
        entry.textOffset,
        entry.chapters.first.title.length + 2 + body.indexOf('第1章'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('offline with no downloads does not offer online start', (
    tester,
  ) async {
    final f = await detail(tester, (f, all) async {
      await f.services.books.store.saveBook(
        f.book,
        chapters: all,
        favorite: true,
      );
    });
    final requests = List.of(f.http.requests);
    await tap(tester, find.text('仅离线'));
    expect(find.textContaining('暂无离线章节'), findsOneWidget);
    expect(find.text('开始阅读'), findsNothing);
    expect(f.http.requests, requests);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  for (final gap in [false, true]) {
    testWidgets('reopen partial catalog at 65 percent, gap = $gap', (
      tester,
    ) async {
      final f = await detail(tester, (f, all) async {
        final books = f.services.books;
        await books.store.saveBook(
          f.book,
          chapters: all,
          last: gap ? all.last : all.first,
          position: .65,
        );
        await books.store.saveText(f.book, all.first, '没有标题的正文。');
        await BookCatalogRebuild(books).rebuild(
          (await books.store.entry(f.book))!,
          [defaultChapterRule],
          CancellationToken(),
          available: () => true,
        );
      });
      if (gap) {
        expect(find.textContaining('当前目录无法定位'), findsOneWidget);
        expect(find.text('开始阅读'), findsNothing);
        expect(find.byTooltip('继续阅读'), findsNothing);
        await tap(tester, find.text('原目录'));
        expect(find.byTooltip('继续阅读'), findsOneWidget);
        expect(find.textContaining('65%'), findsOneWidget);
      } else {
        expect(find.textContaining('65%'), findsOneWidget);
        await tap(tester, find.text('仅离线'));
        await tap(tester, find.text('原目录'));
        expect(find.textContaining('65%'), findsOneWidget);
        await tap(tester, find.text('重建目录'));
        expect(
          tester
              .widget<FilterChip>(find.widgetWithText(FilterChip, '仅离线'))
              .selected,
          isTrue,
        );
        await tap(tester, find.byTooltip('继续阅读'));
        final viewport = find.byType(ReaderViewport);
        await until(tester, () => viewport.evaluate().isNotEmpty);
        expect(tester.widget<ReaderViewport>(viewport).initial.fraction, .65);
        await tester.pump(const Duration(seconds: 5));
        Navigator.of(tester.element(viewport)).pop();
        await tester.pumpAndSettle();
        await until(
          tester,
          () => find.textContaining('65%').evaluate().isNotEmpty,
        );
      }
      await tester.runAsync(() async {
        final entry = (await f.services.books.store.entry(f.book))!;
        expect(
          entry.last,
          (gap ? entry.chapters.last : entry.chapters.first).id,
        );
        expect(entry.position, .65);
      });
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  test(
    'offline ignores reading cache and does not fetch missing images or try another source',
    () async {
      final f = await BookEditionsFixture.create(serveTargetChapters: true);
      addTearDown(f.close);
      final books = f.services.books;
      final token = CancellationToken();
      final chapter = (await books.chapters(f.book, token)).last;
      await books.readText(f.book, chapter, token);
      final requests = List.of(f.http.requests);
      await expectLater(
        books.readWithFallback(f.book, chapter, token, offlineOnly: true),
        throwsFormatException,
      );
      await expectLater(
        books.chapterImages(f.book, chapter, token, offlineOnly: true),
        throwsFormatException,
      );
      await expectLater(
        books.chapterImageBytes(
          f.book,
          chapter.uri,
          token,
          chapter: chapter,
          offlineOnly: true,
        ),
        throwsFormatException,
      );
      expect(f.http.requests, requests);
    },
  );
  for (final resume in [false, true]) {
    testWidgets(
      'offline ${resume ? 'resume' : 'chapter'} never fetches missing chapters',
      (tester) async {
        final f = await detail(tester, (f, all) async {
          final books = f.services.books;
          await books.store.saveBook(
            f.book,
            chapters: all,
            favorite: true,
            last: resume ? all.first : null,
            position: resume ? 0.65 : null,
          );
          await f.services.bookDownloads
              .start(f.book, all, const BookDownloadPlan(1, 1, false))
              .done;
        });
        final requests = List.of(f.http.requests);
        await tap(tester, find.text('仅离线'));
        if (resume) {
          await tap(tester, find.byTooltip('定位当前章节'));
          expect(
            tester
                .widget<FilterChip>(find.widgetWithText(FilterChip, '仅离线'))
                .selected,
            isTrue,
          );
        }
        await tap(
          tester,
          resume
              ? find.byTooltip('继续阅读')
              : find.widgetWithText(ListTile, '第1章 标题0'),
        );
        await until(
          tester,
          () => find.byType(ReaderViewport).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 3));
        await tester.tapAt(tester.getCenter(find.byType(ReaderViewport)));
        await tester.pump(const Duration(milliseconds: 400));
        await tap(tester, find.byTooltip('下一章'));
        await until(
          tester,
          () => find.textContaining('本章没有离线正文').evaluate().isNotEmpty,
        );
        await tap(tester, find.text('重试正文'));
        await until(tester, () => find.text('打开章节目录').evaluate().isNotEmpty);
        await tap(tester, find.text('打开章节目录'));
        await tester.pump(const Duration(milliseconds: 400));
        final sheet = find.byType(BottomSheet);
        expect(
          find.descendant(of: sheet, matching: find.text('第2章 标题1')),
          findsNothing,
        );
        await tap(
          tester,
          find.descendant(
            of: sheet,
            matching: find.widgetWithText(ListTile, '第1章 标题0'),
          ),
        );
        await until(
          tester,
          () => find.byType(ReaderViewport).evaluate().isNotEmpty,
        );
        await tester.pump(const Duration(seconds: 4));
        expect(f.http.requests, requests);
        expect(f.targetAttempts, {0: 1});
        if (resume) {
          expect((await shelf(tester, f)).position, .65);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  testWidgets(
    'offline never substitutes the first available chapter for progress',
    (tester) async {
      final f = await detail(tester, (f, all) async {
        await f.services.books.store.saveBook(
          f.book,
          chapters: all,
          last: all.last,
          position: .37,
        );
        await f.services.books.store.saveText(f.book, all.first, '离线内容');
      });
      final requests = List.of(f.http.requests);
      await tap(tester, find.text('仅离线'));
      expect(find.textContaining('上次阅读的章节暂时无法离线打开'), findsOneWidget);
      expect(find.byTooltip('继续阅读'), findsNothing);
      expect(find.text('开始阅读'), findsNothing);
      expect(f.http.requests, requests);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  for (final missing in [false, true]) {
    testWidgets('single chapter in a truncated catalog, missing = $missing', (
      tester,
    ) async {
      final f = await detail(tester, (f, all) async {
        final store = f.services.books.store;
        await store.saveBook(
          f.book,
          chapters: all.skip(1).toList(),
          favorite: true,
        );
        final key = 'books_shelf:${f.book.id}';
        await store.write(key, {
          ...await store.read(key) as Map,
          'catalogOmitted': 1,
        });
        if (missing) f.targetChapterCount = 1;
      });
      await tap(
        tester,
        find.descendant(
          of: find.widgetWithText(ListTile, '第2章 标题1'),
          matching: find.byTooltip('下载章节'),
        ),
      );
      await until(
        tester,
        () => f.services.bookDownloads.active(f.book) == null,
      );
      if (missing) {
        expect(f.targetAttempts, isEmpty);
        await until(
          tester,
          () => find.textContaining('所选章节已变化').evaluate().isNotEmpty,
        );
      } else {
        expect(f.targetAttempts, {1: 1});
        await until(
          tester,
          () => find.byTooltip('管理离线章节').evaluate().isNotEmpty,
        );
        await tap(tester, find.byTooltip('管理离线章节'));
        await tap(tester, find.text('重新下载本章'));
        await until(
          tester,
          () =>
              f.targetAttempts[1] == 2 &&
              f.services.bookDownloads.active(f.book) == null,
        );
        expect(f.targetAttempts, {1: 2});
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
  testWidgets('cancel keeps text, rebuilt catalog, progress and notes', (
    tester,
  ) async {
    final f = await detail(tester, (f, all) async {
      final books = f.services.books;
      await books.store.saveBook(
        f.book,
        chapters: all,
        last: all.first,
        position: .65,
      );
      await books.store.saveText(f.book, all.first, '第一章正文');
      await books.store.addAnnotation(f.book, {'note': '测试笔记'});
      await BookCatalogRebuild(books).rebuild(
        (await books.store.entry(f.book))!,
        [defaultChapterRule],
        CancellationToken(),
        available: () => true,
      );
    });
    await tap(tester, find.text('原目录'));
    await tap(tester, find.byTooltip('管理离线章节'));
    await tap(tester, find.text('取消'));
    final books = f.services.books;
    await tester.runAsync(() async {
      expect(await books.store.savedText(f.book), hasLength(1));
      expect(await BookCatalogRebuild(books).catalog(f.book), hasLength(1));
      expect((await books.store.entry(f.book))!.position, .65);
      expect((await books.store.annotations(f.book)).single['note'], '测试笔记');
    });
    await tap(tester, find.byTooltip('管理离线章节'));
    await tap(tester, find.text('确认删除'));
    await until(tester, () => find.byTooltip('管理离线章节').evaluate().isEmpty);
    await tester.runAsync(() async {
      expect(await books.store.savedText(f.book), isEmpty);
      expect(await BookCatalogRebuild(books).catalog(f.book), isEmpty);
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_download_dialog.dart';
import 'package:zero_player/features/books/presentation/book_detail_page.dart';
import 'package:zero_player/features/books/presentation/book_download_management_page.dart';

import '../../test_support/book_editions_fixture.dart';

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 300 && !ready(); i++) {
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
        .map((w) => w.data)
        .join(' '),
  );
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _until(tester, () => finder.evaluate().isNotEmpty);
  await tester.ensureVisible(finder.first);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.tap(finder.first);
  await tester.pump(const Duration(milliseconds: 350));
}

Future<BookEditionsFixture> _fixture(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(360, 800);
  addTearDown(tester.view.reset);
  final fixture = (await tester.runAsync(() async {
    final f = await BookEditionsFixture.create(
      directText: '第1章 标题0\n第一段正文\n第2章 标题1\n第二段正文\n第3章 标题2\n第三段正文',
      serveTargetChapters: true,
    );
    f.http.stallDirect = true;
    final books = f.services.books;
    final catalog = await books.chapters(f.book, CancellationToken());
    await books.store.saveBook(f.book, chapters: catalog, favorite: true);
    return f;
  }))!;
  addTearDown(() => tester.runAsync(fixture.close));
  return fixture;
}

void main() {
  testWidgets('invalid chapter ranges explain how to enable Start', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showBookDownloadDialog(context, 3, omitted: 4),
            child: const Text('下载'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('指定区间'));
    await tester.pumpAndSettle();
    final start = find.widgetWithText(FilledButton, '开始下载');
    await tester.enterText(find.byType(TextField).first, '5');
    await tester.enterText(find.byType(TextField).last, '4');
    await tester.pump();
    expect(find.text('结束章节不能早于起始章节'), findsOneWidget);
    expect(tester.widget<FilledButton>(start).onPressed, isNull);
    await tester.enterText(find.byType(TextField).last, '8');
    await tester.pump();
    expect(find.text('请输入 1 到 7 之间的章节序号'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '7');
    await tester.pump();
    expect(tester.widget<FilledButton>(start).onPressed, isNotNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('detail can leave a stalled TXT without leaving the catalog', (
    tester,
  ) async {
    final f = await _fixture(tester);
    await tester.pumpWidget(
      MaterialApp(
        home: BookDetailPage(services: f.services, initial: f.book),
      ),
    );
    await _until(
      tester,
      () =>
          find.text('仅离线').evaluate().isNotEmpty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty,
    );
    await _tap(tester, find.widgetWithText(OutlinedButton, '离线下载'));
    await _tap(tester, find.text('开始下载'));
    await _until(
      tester,
      () =>
          f.http.directRequests == 1 &&
          find.text('改为逐章下载').evaluate().isNotEmpty,
    );
    expect(f.targetChapterRequests, 0);
    final task = f.services.bookDownloads.active(f.book)!;
    expect(task.canSwitchToChapters, isTrue);
    await _tap(tester, find.byTooltip('目录回到开头'));
    expect(find.text('改为逐章下载').hitTestable(), findsOneWidget);
    final before = tester.widget<FilterChip>(
      find.widgetWithText(FilterChip, '仅离线'),
    );
    task.changed();
    await tester.pump();
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '仅离线')),
      same(before),
    );
    await _tap(tester, find.text('改为逐章下载'));
    await _until(
      tester,
      () =>
          f.services.bookDownloads.active(f.book) == null &&
          find.byTooltip('暂停下载').evaluate().isEmpty,
    );
    expect(task.status, BookDownloadStatus.completed, reason: task.error);
    expect(f.http.directRequests, 1);
    expect(f.targetAttempts, {0: 1, 1: 1, 2: 1});
    expect(task.savedChapterIds, hasLength(3));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'manager repaints one task, pauses TXT and resumes the stored plan',
    (tester) async {
      final f = await _fixture(tester);
      final manager = f.services.bookDownloads;
      final books = f.services.books;
      final task = (await tester.runAsync(() async {
        final other = Book(
          f.book.sourceId,
          BookKind.text,
          '另一本书',
          '作者',
          f.book.uri.resolve('/other'),
        );
        final chapter = BookChapter('序章', other.uri.resolve('/chapter/first'));
        await books.store.saveBook(other, chapters: [chapter], favorite: true);
        await books.store.saveText(other, chapter, '已保存的内容');
        final catalog = await books.chapters(f.book, CancellationToken());
        return manager.start(
          f.book,
          catalog,
          const BookDownloadPlan(
            1,
            3,
            false,
            fullBook: true,
            preferDirect: true,
          ),
        );
      }))!;
      await tester.pumpWidget(
        MaterialApp(home: BookDownloadManagementPage(services: f.services)),
      );
      await _until(
        tester,
        () =>
            f.http.directRequests == 1 &&
            find.text('改为逐章下载').evaluate().isNotEmpty,
      );
      final before = tester.widget<Text>(find.text('另一本书'));
      task.changed();
      await tester.pump();
      expect(tester.widget<Text>(find.text('另一本书')), same(before));
      await _tap(tester, find.text('暂停下载'));
      await _until(tester, () => find.text('继续计划内未完成章节').evaluate().isNotEmpty);
      expect(task.status, BookDownloadStatus.paused);
      expect(f.targetChapterRequests, 0);
      await _tap(tester, find.text('继续计划内未完成章节'));
      await _until(
        tester,
        () =>
            f.http.directRequests == 2 &&
            find.text('改为逐章下载').evaluate().isNotEmpty,
      );
      await _tap(tester, find.text('改为逐章下载'));
      await _until(tester, () => find.text('已离线 3 章').evaluate().isNotEmpty);
      expect(f.targetAttempts, {0: 1, 1: 1, 2: 1});
      expect(find.text('继续计划内未完成章节'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

import 'package:flutter/material.dart';
import 'package:zero_player/features/settings/domain/book_parallelism.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/presentation/book_download_management_page.dart';
import '../../test_support/book_editions_fixture.dart';
import 'package:zero_player/features/books/data/book_shelf_lists.dart';
import 'package:zero_player/features/books/presentation/book_download_dialog.dart';

void main() {
  test(
    'preserves a requested range while a truncated directory is unavailable, then resumes by full order',
    () async {
      final f = await BookEditionsFixture.create(serveTargetChapters: true);
      addTearDown(f.close);
      final books = f.services.books;
      final manager = f.services.bookDownloads;
      final store = books.store;
      final all = await books.chapters(f.book, CancellationToken());
      final window = all.skip(1).toList();
      await store.saveBook(f.book, chapters: window, favorite: true);
      final shelf = 'books_shelf:${f.book.id}';
      await store.write(shelf, {
        ...await store.read(shelf) as Map,
        'catalogOmitted': 1,
      });
      f.http.targetChapterCount = 0;
      final attempt = manager.start(
        f.book,
        window,
        const BookDownloadPlan(1, 1, false),
      );
      await attempt.done;
      expect(attempt.error, isNotNull);
      expect(f.targetChapterRequests, 0);
      final plan = BookDownloadPlan.fromJson(
        await store.read('books_download:${f.book.id}'),
      );
      expect(plan!.chapterIds, isNull);
      f.http.targetChapterCount = 3;
      final resumed = manager.start(f.book, window, plan);
      await resumed.done;
      expect(resumed.error, isNull);
      expect(f.targetAttempts, {0: 1});
      expect((await store.entry(f.book))!.catalogOmitted, 0);
      expect(await store.read('books_download:${f.book.id}'), isNull);
    },
  );

  testWidgets(
    'range numbers are based on the complete catalog even when a local window is truncated',
    (tester) async {
      BookDownloadSelection? chosen;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                chosen = await showBookDownloadDialog(
                  context,
                  24000,
                  omitted: 4,
                );
              },
              child: const Text('下载'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('指定区间'));
      await tester.pumpAndSettle();
      expect(find.textContaining('约 24004 章'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, '24003');
      await tester.pumpAndSettle();
      await tester.tap(find.text('开始下载'));
      await tester.pumpAndSettle();
      expect(chosen!.plan.fullBook, isFalse);
      expect(chosen!.plan.first, 24003);
      expect(chosen!.plan.last, 24004);
    },
  );

  testWidgets('retry from the failure list requests only checked chapters', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(() async {
      final fixture = await BookEditionsFixture.create(
        serveTargetChapters: true,
        targetTransientFailures: {
          0: [404],
          2: [404],
        },
      );
      final catalog = await fixture.services.books.chapters(
        fixture.book,
        CancellationToken(),
      );
      await fixture.services.bookDownloads
          .start(fixture.book, catalog, const BookDownloadPlan(1, 3, false))
          .done;
      return fixture;
    }))!;
    addTearDown(() => tester.runAsync(fixture.close));
    await tester.pumpWidget(
      MaterialApp(home: BookDownloadManagementPage(services: fixture.services)),
    );
    Future<void> until(bool Function() ready) async {
      for (var i = 0; i < 200 && !ready(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 25));
      }
      expect(ready(), isTrue);
    }

    await until(() => find.text('查看并重试失败章节').evaluate().isNotEmpty);
    await tester.tap(find.byTooltip('书籍下载与搜索并发'));
    await tester.pumpAndSettle();
    expect(find.text('目录分页'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey(BookPool.text)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('6').hitTestable().last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await until(() => fixture.services.books.parallelism[BookPool.text] == 6);
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看并重试失败章节'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 / 2 章'), findsOneWidget);
    await tester.tap(find.text('清空选择'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '用原源重试所选章节'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byType(CheckboxListTile).first);
    await tester.pump();
    await tester.tap(find.text('用原源重试所选章节'));
    await until(
      () =>
          fixture.targetChapterRequests == 4 &&
          fixture.services.bookDownloads.active(fixture.book) == null,
    );
    expect(fixture.targetAttempts, {0: 2, 1: 1, 2: 1});
    expect(fixture.http.fastSearches, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  _privateListLoadingTest();
  testWidgets('latest aggregation belongs to full-book text downloads', (
    tester,
  ) async {
    BookDownloadSelection? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              chosen = await showBookDownloadDialog(
                context,
                30,
                hasDirectText: true,
              );
            },
            child: const Text('下载'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(find.text('全本'), findsOneWidget);
    expect(find.text('优先整本下载 TXT'), findsOneWidget);
    await tester.tap(find.text('聚合最新'));
    await tester.tap(find.text('指定区间'));
    await tester.pumpAndSettle();
    expect(find.text('聚合最新'), findsNothing);
    expect(find.text('优先整本下载 TXT'), findsNothing);
    await tester.tap(find.text('全本'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始下载'));
    await tester.pumpAndSettle();
    expect(chosen!.plan.fullBook, isTrue);
    expect(chosen!.plan.preferDirect, isTrue);
    expect(chosen!.plan.aggregateLatest, isTrue);
    expect(chosen!.plan.last, 30);
    expect(chosen!.target.space, BookShelfSpace.public);
  });

  testWidgets('non-text downloads do not expose latest aggregation', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showBookDownloadDialog(
              context,
              10,
              allowAggregateLatest: false,
            ),
            child: const Text('下载'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(find.text('聚合最新'), findsNothing);
    expect(find.text('全本'), findsOneWidget);
  });

  testWidgets('download can target a private shelf list', (tester) async {
    BookDownloadSelection? chosen;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              chosen = await showBookDownloadDialog(
                context,
                8,
                publicLists: const [
                  ShelfList('1', '在追', ShelfListKind.group, {}),
                ],
                privateLists: const [
                  ShelfList('2', '夜深', ShelfListKind.list, {}),
                ],
              );
            },
            child: const Text('下载'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('私密书架'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButton<String?>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('书单 · 夜深').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('开始下载'));
    await tester.pumpAndSettle();
    expect(chosen!.target.isPrivate, isTrue);
    expect(chosen!.target.listName, '夜深');
  });
}

void _privateListLoadingTest() {
  testWidgets('switching private space loads lists after authentication', (
    tester,
  ) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showBookDownloadDialog(
              context,
              8,
              loadPrivateLists: () async {
                calls++;
                return const [
                  ShelfList('private-list', '解锁后书单', ShelfListKind.list, {}),
                ];
              },
            ),
            child: const Text('下载'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('私密书架'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    await tester.tap(find.byType(DropdownButton<String?>));
    await tester.pumpAndSettle();
    expect(find.text('书单 · 解锁后书单'), findsOneWidget);
  });
}

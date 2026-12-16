import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_chapter_version_dialog.dart';

import '../../test_support/book_fixture_source.dart';
import '../../test_support/book_summary_fixture.dart'
    show saveBookSummaryChapter;
import '../../test_support/mobile_app_fixture.dart';

void main() {
  for (final desktop in [true, false]) {
    testWidgets(
      '分支时间线在${desktop ? '宽屏' : '手机'}对照同章冲突并按选择合并，再直接阅读',
      (tester) => _checkTimeline(tester, desktop),
    );
  }
}

Future<void> _checkTimeline(WidgetTester tester, bool desktop) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final token = CancellationToken();
  final books = fixture.services.books;
  final source = bookFixtureSource('timeline.example');
  final book = Book(
    source.id,
    BookKind.text,
    '渡口',
    '',
    source.endpoint.resolve('/book'),
  );
  final chapters = [
    for (final title in ['灯火', '来信', '天明'])
      BookChapter(title, source.endpoint.resolve('/chapter/$title')),
  ];
  final variants = BookChapterVariants(books, book, chapters.first);
  const river = '船队等到了渡船。';
  const shore = '船队在岸边过夜。';
  const letter = '驿卒送来一封信。';

  Future<BookWorkBranch> change(
    int index,
    String text, {
    BookWorkBranch? branch,
  }) async {
    final chapter = chapters[index];
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).readLocal(book, chapter, token);
    final scope = BookChapterVariants(books, book, chapter);
    final edit = await scope.adopt(
      anchor: snapshot.anchor(0, snapshot.body.length),
      start: 0,
      end: snapshot.body.length,
      name: text,
      text: text,
      token: token,
    );
    return scope.addChapterToWorkBranch(
      chapterBranchId: edit.id,
      chapterRevision: edit.revisions.single,
      token: token,
      existing: branch,
      newName: branch == null ? '渡河' : null,
    );
  }

  await tester.runAsync(() async {
    await books.importSources([source]);
    await books.saveSource(source, {'enabled': true});
    await books.store.saveBook(book, chapters: chapters, favorite: true);
    await saveBookSummaryChapter(books, book, chapters.first, '一行人抵达渡口。');
    await saveBookSummaryChapter(books, book, chapters[1], '一夜无事。');
    final base = await change(0, '一行人在河边生火。');
    final fork = await variants.forkWorkBranch(
      source: base,
      revision: base.head!,
      name: '留宿',
      token: token,
    );
    await change(0, river, branch: base);
    final other = await change(0, shore, branch: fork);
    await change(1, letter, branch: other);
  });

  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = desktop
      ? const Size(1280, 840)
      : const Size(360, 740);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  BookWorkReading? opened;
  final bodies = <String>[];
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => showBookWorkBranches(
              context,
              variants: variants,
              catalog: chapters,
              token: token,
              allowed: () => !token.isCancelled,
              accessChanges: books.policy,
              openReading: (_, reading) async {
                for (final chapter in chapters.take(2)) {
                  bodies.add((await reading.read(chapter, token)).body);
                }
                opened = reading;
              },
            ),
            child: const Text('打开分支'),
          ),
        ),
      ),
    ),
  );
  Future<void> tap(String label) async {
    final action = find.text(label).hitTestable();
    await fixture.waitFor(tester, () => action.evaluate().isNotEmpty);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(action.first);
    await tester.pump();
  }

  await tap('打开分支');
  await tap('渡河');
  await fixture.waitFor(tester, () => find.text('剧情时间线').evaluate().isNotEmpty);
  expect(find.textContaining(river), findsOneWidget);
  expect(
    find.widgetWithText(ListTile, '留宿'),
    desktop ? findsOneWidget : findsNothing,
  );
  await tap('转到「留宿」');
  await tap('从版本 1 分出 · 渡河');
  await fixture.waitFor(
    tester,
    () => find.text('转到「留宿」').evaluate().isNotEmpty,
  );
  await tap('合并分支');
  final pending = find.widgetWithText(FilledButton, '还有 1 处冲突待选');
  await fixture.waitFor(tester, () => pending.evaluate().isNotEmpty);
  expect(tester.widget<FilledButton>(pending).onPressed, isNull);
  expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
  await tap('对照');
  await fixture.waitFor(tester, () => find.text('返回选择').evaluate().isNotEmpty);
  expect(find.text(river), findsOneWidget);
  expect(find.text(shore), findsOneWidget);
  await tap(desktop ? '采用来源' : '保留当前');
  final count = desktop ? 2 : 1;
  await tap('确认合并 $count 章');
  final result = find.textContaining('已合并 $count 章');
  await fixture.waitFor(tester, () => result.evaluate().isNotEmpty);
  expect(find.textContaining('从「留宿」合入'), findsNWidgets(count));
  await tap('阅读最新版本');
  await fixture.waitFor(
    tester,
    () =>
        opened != null &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty,
  );
  expect(opened!.label, '渡河 · 版本 ${2 + count}');
  expect(bodies, [desktop ? shore : river, letter]);
  expect(opened!.canOpen(chapters.last), isFalse);
  expect(tester.takeException(), isNull);
}

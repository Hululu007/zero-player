part of 'book_reading_selection_test.dart';

Future<void> _branchSummaryRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final prompts = <BookAssistantPrompt>[];
  await tester.runAsync(
    () => fixture.initialize(
      assistant: BookReadingAssistant(
        FakeBookAssistantProvider((prompt, token) async {
          token.check();
          prompts.add(prompt);
          return '摘要 ${prompt.quote}';
        }),
      ),
    ),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, first) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  final books = fixture.services.books;
  final catalog = (await tester.runAsync(() async {
    final catalog = await saveBookSummaryFixture(books, book, first);
    await saveBookSummaryBranch(books, book, catalog);
    return catalog;
  }))!;
  await _mountNovel(tester, fixture, book, catalog.first, catalog: catalog);
  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = counters);
  final requests = PerformanceCounters.snapshot()['network.started'];
  await _summarizeOpeningChapter(tester, fixture);
  final originals = prompts.toList();
  expect(originals, hasLength(2));

  await _openReaderTools(tester, fixture, '本章版本');
  await _tapSummaryBranch(tester, fixture, find.text('全书分支'));
  await _tapSummaryBranch(
    tester,
    fixture,
    find.widgetWithText(ListTile, summaryBranchName),
  );
  await fixture.waitFor(
    tester,
    () => find.widgetWithText(ListTile, '版本 2').evaluate().isNotEmpty,
  );
  await _tapSummaryBranch(
    tester,
    fixture,
    find.widgetWithText(ListTile, '版本 1'),
  );
  await _tapSummaryBranch(tester, fixture, find.text('阅读此版本'));
  final reader = find.byType(BookReaderPage);
  await fixture.waitFor(
    tester,
    () =>
        tester.widgetList<BookReaderPage>(reader).lastOrNull?.workReading !=
            null &&
        find.byType(ReaderViewport).hitTestable().evaluate().isNotEmpty,
  );
  await _summarizeOpeningChapter(tester, fixture, branch: true);
  final branch = prompts.skip(2).toList();
  expect(
    branch.map((prompt) => prompt.quote),
    originals.map((prompt) => prompt.quote),
  );
  expect(
    branch
        .map((prompt) => prompt.id)
        .toSet()
        .intersection(originals.map((prompt) => prompt.id).toSet()),
    isEmpty,
  );

  await _openReaderTools(tester, fixture, '整书提要');
  expect(find.text('$summaryBranchName · 版本 1'), findsWidgets);
  await _setSummaryReadRange(tester);
  await _generateSummaryVolume(tester, fixture);
  expect(prompts.skip(4).map((prompt) => prompt.quote), [
    summaryEarlyPoint,
    summaryBranchPoint,
  ]);
  expect(find.text(summaryLaterVolume), findsNothing);
  await _expectHistoricalBranchCitation(tester, fixture);
  expect(PerformanceCounters.snapshot()['network.started'], requests);
  expect(tester.takeException(), isNull);
}

Future<void> _expectHistoricalBranchCitation(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  final late = find.widgetWithText(ListTile, '摘要 $summaryBranchPoint');
  await _tapSummaryControl(
    tester,
    find.descendant(of: late, matching: find.text('查看第 3 章原文')),
  );
  final viewport = find.byType(ReaderViewport);
  await fixture.waitFor(
    tester,
    () =>
        tester.widgetList<ReaderViewport>(viewport).lastOrNull?.highlight !=
        null,
  );
  final view = tester.widgetList<ReaderViewport>(viewport).last;
  final range = view.highlight!;
  expect(view.text.substring(range.start, range.end), summaryBranchPoint);
  expect(range.start, greaterThan(view.text.indexOf(summaryRepeatedPhrase)));
  expect(view.text, isNot(contains(summaryNewerPoint)));
  final reader = find.byType(BookReaderPage);
  expect(
    tester.widgetList<BookReaderPage>(reader).last.workReading?.label,
    '$summaryBranchName · 版本 1',
  );
}

Future<void> _tapSummaryBranch(
  WidgetTester tester,
  MobileAppFixture fixture,
  Finder target,
) async {
  final active = target.hitTestable();
  await fixture.waitFor(tester, () => active.evaluate().isNotEmpty);
  await tester.tap(active);
  await tester.pump();
}

Future<void> _summarizeOpeningChapter(
  WidgetTester tester,
  MobileAppFixture fixture, {
  bool branch = false,
}) async {
  await _openReaderTools(tester, fixture, '本章摘要');
  if (branch) expect(find.text('$summaryBranchName · 版本 1'), findsWidgets);
  await _tapSummaryBranch(tester, fixture, find.text('开始总结'));
  await fixture.waitFor(
    tester,
    () => find.text('2 / 2 段').evaluate().isNotEmpty,
  );
  await _tapSummaryBranch(tester, fixture, find.text('关闭'));
  await tester.pumpAndSettle();
}

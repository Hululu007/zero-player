part of 'phase_two_work_edition_test.dart';

Future<void> _workStorySearchRoute(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-work-story-search-');
  final services = AppServices.scoped(root, AppDatabase.memory());
  final savedCounter = PerformanceCounters.enabled;
  final useInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
  try {
    if (useInput) tester.testTextInput.register();
    await _prepareTrialShelf(services);
    final fixture = await BookWorkContinuityFixture.seed(
      services,
      chapterTitles: storySearchChapters,
    );
    final branch = await seedStorySearchNotes(fixture);
    PerformanceCounters.enabled = true;
    await _openContinuityBranch(tester, fixture, branch: branch);
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _jumpContinuity(
      tester,
      2,
      BookWorkContinuityFixture.narratorQuote,
      title: storySearchChapters[2],
    );
    await _openContinuityReport(tester);
    await _verifyEarlierStorySearch(tester);
    await _tapActiveTrial(tester, '关闭');
    await _jumpContinuity(
      tester,
      3,
      BookWorkContinuityFixture.inheritBody,
      title: storySearchChapters[3],
    );
    await _openContinuityReport(tester);
    await _includeEarlierStory(tester);
    await _expectStorySearch(tester, '第二卷 青姐', [searchReturn]);
    await _expectStorySearch(tester, '南塔密钥', [searchFuture]);
    await _expectStorySearch(tester, '第 ２ 章 船工青', [searchBoatman]);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    debugPrintSynchronously('ZP_WORK_STORY_SEARCH_SCOPE_AND_ALIASES_VERIFIED');
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    if (useInput) tester.testTextInput.unregister();
    PerformanceCounters.enabled = savedCounter;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _verifyEarlierStorySearch(WidgetTester tester) async {
  await _expectStorySearch(tester, '阿青', [searchBoatman]);
  await _includeEarlierStory(tester);
  await _verifyStorySearchResults(tester, [searchGuard, searchBoatman]);
  final field = find.widgetWithText(TextField, '检索人物、别名或提纲');
  expect(tester.widget<TextField>(field).controller?.text, '阿青');
  await _expectStorySearch(tester, '青姐　铜钥', [searchGuard]);
  await _expectStorySearch(tester, '河口 阿青', [searchBoatman]);
  await _expectStorySearch(tester, '她', [
    searchGuard,
    searchMessenger,
    searchBoatman,
  ]);
  await _expectStorySearch(tester, '青姐 船牌', []);
  await _expectStorySearch(tester, '第二卷 青姐', []);
  await _expectStorySearch(tester, '南塔密钥', []);
}

Future<void> _expectStorySearch(
  WidgetTester tester,
  String query,
  List<String> expected,
) async {
  final field = find.widgetWithText(TextField, '检索人物、别名或提纲');
  await _until(
    tester,
    () => field.evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
  await tester.ensureVisible(field);
  await tester.enterText(field, query);
  await tester.pumpAndSettle();
  await _verifyStorySearchResults(tester, expected);
}

Future<void> _verifyStorySearchResults(
  WidgetTester tester,
  List<String> expected,
) async {
  final dialog = find.widgetWithText(AlertDialog, '本章衔接');
  final rows = find.descendant(of: dialog, matching: find.byType(ListTile));
  if (expected.isEmpty) {
    await _until(
      tester,
      () => find.text('当前范围无匹配条目').evaluate().length == 1,
      failure: () => _trialDialogState(tester),
    );
  } else {
    await _until(
      tester,
      () => rows.evaluate().length == expected.length,
      failure: () => _trialDialogState(tester),
    );
  }
  final contents = tester
      .widgetList<ListTile>(rows)
      .map((row) => (row.subtitle! as Text).data!.split('\n').last);
  expect(contents, unorderedEquals(expected));
}

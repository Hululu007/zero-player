part of 'phase_two_local_excerpt_test.dart';

Future<void> _checkConfiguredSummary(
  WidgetTester tester, {
  bool branch = false,
}) {
  final endpoint = Uri.https(
    'summary-model.fixture.example',
    '/v1/chat/completions',
  );
  final reply = utf8.encode(
    configuredSummaryFixtureReply(sources: const ['1.1', '3.1', '3.2']),
  );
  final http = ModelHttpFixture(
    endpoint,
    (_) => (
      status: HttpStatus.ok,
      headers: {HttpHeaders.contentTypeHeader: 'application/json'},
      body: Stream.value(reply),
    ),
  );
  return http.run(
    () => _withOfflineReader(
      tester,
      summaryFirstBody,
      (services) async {
        if (branch) await _openNativeSummaryBranch(tester);
        await _verifyNativeSummary(tester, services, http, branch: branch);
      },
      fullCatalog: true,
      modelRequests: 1,
      setup: (services) async {
        await configureSummaryFixtureModel(services);
      },
      setupCatalog: (services, book, first) async {
        final catalog = await saveBookSummaryFixture(
          services.books,
          book,
          first,
        );
        if (branch) await saveBookSummaryBranch(services.books, book, catalog);
      },
    ),
  );
}

Future<void> _openNativeSummaryBranch(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('阅读菜单'));
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text('本章版本'));
  await _tap(tester, find.text('全书分支'));
  await _tap(tester, find.widgetWithText(ListTile, summaryBranchName));
  await _until(tester, () => find.text('版本 2').evaluate().isNotEmpty);
  await _tap(tester, find.widgetWithText(ListTile, '版本 1'));
  await _tap(tester, find.widgetWithText(FilledButton, '阅读此版本'));
  final page = _nativeSummaryEdition(branch: true);
  final viewport = find.descendant(
    of: page,
    matching: find.byType(ReaderViewport),
  );
  await _until(
    tester,
    () =>
        page.evaluate().length == 1 &&
        viewport.hitTestable().evaluate().isNotEmpty,
  );
}

Future<void> _verifyNativeSummary(
  WidgetTester tester,
  AppServices services,
  ModelHttpFixture http, {
  required bool branch,
}) async {
  await _openNativeSummaryVolume(tester, branch: branch);
  await _openNativeSummaryReview(tester, grant: true);
  expect(
    services.externalSharingPolicy.consents.map((target) => target.purpose),
    [ExternalSharingPurpose.summary],
  );
  final reviewed = await _readNativeSummaryPayload(tester);
  expect(http.opened, isEmpty);
  final late = branch ? summaryBranchPoint : summaryLatePoint;
  _expectNativeSummaryWire(reviewed, late, branch: branch);
  await _tap(tester, find.text('确认执行一次'));
  await _until(tester, () => _nativeSummaryFinding().evaluate().isNotEmpty);
  expect(http.opened, [http.endpoint]);
  expect(utf8.decode(http.sent.single.bytes), reviewed);

  await _tap(tester, find.text('关闭'));
  await _until(
    tester,
    () => find
        .widgetWithText(AlertDialog, '整书提要')
        .hitTestable()
        .evaluate()
        .isNotEmpty,
  );
  final before = PerformanceCounters.snapshot()['network.started'] ?? 0;
  for (final (chapter, block, text) in [
    (1, 1, summaryFirstBody),
    (3, 1, summaryEarlyPoint),
    (3, 2, late),
  ]) {
    if (chapter != 1) await _openNativeSummaryVolume(tester, branch: branch);
    await _openNativeSummaryReview(tester, grant: false);
    expect(await _readNativeSummaryPayload(tester), reviewed);
    await _tap(tester, find.text('读取已保存结果'));
    await _until(tester, () => _nativeSummaryFinding().evaluate().isNotEmpty);
    await _visitSavedSource(tester, chapter, block, text, branch: branch);
    expect(http.sent, hasLength(1));
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, before);
  }
  debugPrintSynchronously(
    'ZP_SUMMARY_CITATIONS edition=${branch ? "history-1" : "original"} '
    'sources=1.1,3.1,3.2 coverage=2/3 dispatch=1 revisitRequests=0',
  );
}

Future<void> _openNativeSummaryVolume(
  WidgetTester tester, {
  required bool branch,
}) async {
  await _tap(tester, find.byTooltip('阅读菜单'));
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text('整书提要'));
  await _until(
    tester,
    () => find.widgetWithText(AlertDialog, '整书提要').evaluate().isNotEmpty,
  );
  if (branch) expect(find.text('$summaryBranchName · 版本 1'), findsWidgets);
  await _tapOverview(tester, find.text('已读范围'));
  await _setNativeSummaryCutoff(tester, '3');
  await _startNativeOverview(tester);
  await _until(
    tester,
    () =>
        find.text('覆盖 2 / 3 章（66%）').evaluate().isNotEmpty &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty,
  );
  await _tapOverview(tester, find.text('分卷提要'));
  await _tapOverview(tester, find.text(summaryFirstVolume));
}

Future<void> _visitSavedSource(
  WidgetTester tester,
  int chapter,
  int block,
  String expected, {
  required bool branch,
}) async {
  final action = find.text('查看第 $chapter 章第 $block 段原文');
  await tester.ensureVisible(action);
  await tester.pump();
  await _tap(tester, action);
  final page = _nativeSummaryEdition(branch: branch);
  final reader = find.descendant(
    of: page,
    matching: find.byType(ReaderViewport),
  );
  await _until(tester, () {
    if (reader.evaluate().length != 1) return false;
    final view = tester.widget<ReaderViewport>(reader);
    final range = view.highlight;
    return range != null &&
        view.text.substring(range.start, range.end) == expected;
  }, failure: () => 'Expected saved source $chapter.$block, branch=$branch');
  final view = tester.widget<ReaderViewport>(reader);
  final range = view.highlight!;
  if (chapter == 3) {
    final late = branch ? summaryBranchPoint : summaryLatePoint;
    expect(view.text, endsWith('$summaryEarlyPoint\n\n$late'));
    expect(range.start, view.text.indexOf(expected));
    if (block == 2) {
      expect(
        range.start,
        greaterThan(view.text.indexOf(summaryRepeatedPhrase)),
      );
    }
  }
  if (branch) {
    expect(
      tester.widget<BookReaderPage>(page).workReading?.label,
      '$summaryBranchName · 版本 1',
    );
  }
}

Finder _nativeSummaryEdition({required bool branch}) => find.byWidgetPredicate(
  (item) =>
      item is BookReaderPage &&
      item.workReading?.label == (branch ? '$summaryBranchName · 版本 1' : null),
);

void _expectNativeSummaryWire(
  String reviewed,
  String late, {
  required bool branch,
}) {
  expect(reviewed, isNot(contains(summaryRawOnly)));
  expect(reviewed, isNot(contains(summaryFuturePoint)));
  final material = summaryFixturePayload(reviewed);
  expect(material['coverage'], {
    'first': 1,
    'last': 3,
    'summarized': [1, 3],
    'unavailable': [2],
    'pending': [],
  });
  expect((material['sources'] as List).map((item) => item['id']), [
    '1.1',
    '3.1',
    '3.2',
  ]);
  expect(reviewed, contains(late));
  if (branch) {
    expect(reviewed, isNot(contains(summaryLatePoint)));
    expect(reviewed, isNot(contains(summaryNewerPoint)));
  }
}

Future<void> _openNativeSummaryReview(
  WidgetTester tester, {
  required bool grant,
}) async {
  final action = find.widgetWithText(OutlinedButton, '模型综合提要');
  await _until(
    tester,
    () =>
        action.evaluate().length == 1 &&
        tester.widget<OutlinedButton>(action).onPressed != null,
  );
  await _tapOverview(tester, action);
  await _prepareNativeSummaryRequest(tester, grant: grant);
}

Future<void> _prepareNativeSummaryRequest(
  WidgetTester tester, {
  required bool grant,
  String title = '模型分卷提要',
  int preparationAttempts = 180,
}) async {
  await _until(
    tester,
    () => find.text('总结').evaluate().isNotEmpty,
    attempts: preparationAttempts,
    failure: () {
      final overview = find.widgetWithText(AlertDialog, '整书提要');
      final labels = find.descendant(of: overview, matching: find.byType(Text));
      return 'Waiting for $title. Overview: ${tester.widgetList<Text>(labels).take(18).map((label) => label.data)}';
    },
  );
  if (grant) await _tap(tester, find.text('同意此用途'));
  await _until(
    tester,
    () => find.text('读者同意和适用的监管批准已满足').evaluate().isNotEmpty,
  );
  await _tap(tester, find.text('准备模型请求'));
  await _until(
    tester,
    () => find.widgetWithText(AppBar, title).evaluate().isNotEmpty,
  );
}

Future<String> _readNativeSummaryPayload(WidgetTester tester) async {
  await _tap(tester, find.text('预览请求'));
  final tile = find.widgetWithText(ExpansionTile, '查看完整请求内容');
  await _until(tester, () => tile.evaluate().length == 1);
  await tester.ensureVisible(tile);
  await tester.pump();
  await _tap(tester, tile);
  final fields = find.descendant(
    of: tile,
    matching: find.byType(SelectableText),
  );
  await _until(tester, () => fields.evaluate().length == 1);
  final reviewed = tester.widget<SelectableText>(fields).data!;
  await tester.ensureVisible(tile);
  await tester.pump();
  await _tap(tester, tile);
  return reviewed;
}

Finder _nativeSummaryFinding() => find.byWidgetPredicate(
  (item) => item is SelectableText && item.data == summaryModelFinding,
);

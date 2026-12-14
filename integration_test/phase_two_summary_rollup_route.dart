part of 'phase_two_local_excerpt_test.dart';

Future<void> _checkVolumeRollup(WidgetTester tester) {
  final endpoint = Uri.https(
    'summary-model.fixture.example',
    '/v1/chat/completions',
  );
  final http = ModelHttpFixture(endpoint, (call) {
    final payload = summaryFixturePayload(utf8.decode(call.bytes));
    final coverage = payload['coverage'] as Map;
    final (finding, ids) = payload.containsKey('segments')
        ? (summaryRollupFinding, ['1.1', '14.2'])
        : coverage['first'] == 1
        ? (summaryRollupEarly, ['1.1'])
        : (summaryRollupLate, ['14.2']);
    return (
      status: HttpStatus.ok,
      headers: {HttpHeaders.contentTypeHeader: 'application/json'},
      body: Stream.value(
        utf8.encode(
          chatCompletionFixture(
            jsonEncode({
              'points': [
                {'text': finding, 'sources': ids},
              ],
            }),
          ),
        ),
      ),
    );
  });
  return http.run(
    () => _withOfflineReader(
      tester,
      summaryFirstBody,
      (services) => _verifyVolumeRollup(tester, services, http),
      fullCatalog: true,
      modelRequests: 3,
      setup: (services) async {
        await configureSummaryFixtureModel(services);
      },
      setupCatalog: (services, book, first) =>
          saveLongBookSummaryFixture(services.books, book, first),
    ),
  );
}

Future<void> _verifyVolumeRollup(
  WidgetTester tester,
  AppServices services,
  ModelHttpFixture http,
) async {
  await _openLongSummary(tester);
  await _finishVolumeSegment(
    tester,
    http,
    '第 1–12 章',
    summaryRollupEarly,
    grant: true,
  );
  await _tapVolumeMerge(tester);
  await _until(
    tester,
    () => find.textContaining('有 1 段可用的模型要点').evaluate().isNotEmpty,
  );
  expect(http.sent, hasLength(1));
  await _finishVolumeSegment(tester, http, '第 13–15 章', summaryRollupLate);

  await _openVolumeRollupReview(tester);
  final reviewed = await _readNativeSummaryPayload(tester);
  _expectRollupWire(reviewed);
  expect(http.sent, hasLength(2));
  await _tap(tester, find.text('确认执行一次'));
  await _until(
    tester,
    () => _volumeFinding(summaryRollupFinding).evaluate().isNotEmpty,
  );
  expect(utf8.decode(http.sent.last.bytes), reviewed);
  await _closeVolumeModel(tester, '模型跨段归并');
  await _tap(tester, find.text('关闭'));
  await _until(tester, () => find.text('整书提要').evaluate().isEmpty);

  await _openLongSummary(tester);
  await _openVolumeRollupReview(tester);
  expect(await _readNativeSummaryPayload(tester), reviewed);
  await _tap(tester, find.text('读取已保存结果'));
  await _until(
    tester,
    () => _volumeFinding(summaryRollupFinding).evaluate().isNotEmpty,
  );
  await _tap(tester, find.text('查看第 14 章第 2 段原文'));
  final reader = find.byType(ReaderViewport);
  await _until(
    tester,
    () =>
        tester.widgetList<ReaderViewport>(reader).lastOrNull?.highlight != null,
  );
  final view = tester.widgetList<ReaderViewport>(reader).last;
  final range = view.highlight!;
  expect(view.text.substring(range.start, range.end), summaryLatePoint);
  expect(range.start, greaterThan(view.text.indexOf(summaryRepeatedPhrase)));
  await _invalidateVolumeRollupInput(tester, services);
  await _openCrossVolumeScope(tester);
  expect(http.opened, List.filled(3, http.endpoint));
  expect(http.sent, hasLength(3));
  debugPrint(
    'ZP_VOLUME_ROLLUP_NATIVE reviewed=3 saved=1 coverage=2/15 occurrence=2 dispatch=3 external=0 stale=1 crossVolume=1',
  );
}

Future<void> _invalidateVolumeRollupInput(
  WidgetTester tester,
  AppServices services,
) async {
  final page = _nativeSummaryEdition(branch: false);
  final book = tester.widget<BookReaderPage>(page).book;
  final catalog = (await services.books.store.entry(book))!.chapters;
  await _openLongSummary(tester);
  await _openVolumeRollupReview(tester);
  await _tap(tester, find.text('预览请求'));
  await _until(tester, () => find.text('读取已保存结果').evaluate().isNotEmpty);
  await saveBookSummaryChapter(
    services.books,
    book,
    catalog[2],
    '换版后第 3 章的岸边只剩木棚。',
  );
  await _until(
    tester,
    () => find.widgetWithText(AppBar, '模型跨段归并').evaluate().isEmpty,
  );
  expect(_volumeFinding(summaryRollupFinding), findsNothing);
}

Future<void> _openCrossVolumeScope(WidgetTester tester) async {
  final overview = find.widgetWithText(AlertDialog, '整书提要');
  await _until(tester, () => overview.hitTestable().evaluate().isNotEmpty);
  await _tap(tester, find.text('关闭'));
  await _until(tester, () => overview.evaluate().isEmpty);
  await _showVolumeOverview(tester);
  final whole = find.widgetWithText(ChoiceChip, '整本书');
  await _until(
    tester,
    () =>
        whole.evaluate().length == 1 &&
        tester.widget<ChoiceChip>(whole).onSelected != null,
  );
  await _tapOverview(tester, whole);
  await _startNativeOverview(tester);
  await _until(
    tester,
    () =>
        find.text('覆盖 15 / 16 章（93%）').evaluate().isNotEmpty &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty,
  );
  await _tapOverview(tester, find.text('分卷提要'));
  await _tapOverview(tester, find.text('综合所选范围'));
  await _tapOverview(tester, find.text('综合 第 16 章'));
  await _until(tester, () => find.text('模型授权检查').evaluate().isNotEmpty);
  await _tap(tester, find.text('关闭'));
}

Future<void> _openLongSummary(WidgetTester tester) async {
  await _showVolumeOverview(tester);
  await _tapOverview(tester, find.text('已读范围'));
  await _setNativeSummaryCutoff(tester, '15');
  await _startNativeOverview(tester);
  await _until(
    tester,
    () =>
        find.text('覆盖 14 / 15 章（93%）').evaluate().isNotEmpty &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty,
  );
  await _tapOverview(tester, find.text('分卷提要'));
  expect(find.text(summaryLaterVolume), findsNothing);
  await _tapOverview(tester, find.text(summaryLongVolume));
  await _tapOverview(tester, find.widgetWithText(OutlinedButton, '模型综合提要'));
}

Future<void> _showVolumeOverview(WidgetTester tester) async {
  final notes = find.byTooltip('标注与笔记');
  if (notes.hitTestable().evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('阅读菜单'));
  }
  await _tap(tester, notes);
  await _tap(tester, find.text('整书提要'));
  await _until(
    tester,
    () => find.widgetWithText(AlertDialog, '整书提要').evaluate().isNotEmpty,
  );
}

Future<void> _finishVolumeSegment(
  WidgetTester tester,
  ModelHttpFixture http,
  String range,
  String finding, {
  bool grant = false,
}) async {
  final count = http.sent.length;
  await _tapOverview(tester, find.text('综合 $range'));
  await _prepareNativeSummaryRequest(tester, grant: grant);
  final reviewed = await _readNativeSummaryPayload(tester);
  expect(http.sent, hasLength(count));
  await _tap(tester, find.text('确认执行一次'));
  await _until(tester, () => _volumeFinding(finding).evaluate().isNotEmpty);
  expect(utf8.decode(http.sent.last.bytes), reviewed);
  await _closeVolumeModel(tester, '模型分卷提要');
}

Future<void> _openVolumeRollupReview(WidgetTester tester) async {
  await _tapVolumeMerge(tester);
  await _prepareNativeSummaryRequest(
    tester,
    grant: false,
    title: '模型跨段归并',
    preparationAttempts: 600,
  );
  expect(find.text('带入 2 / 15 章 · 缺 1 章 · 待总结 0 章 · 未纳入 12 章'), findsOneWidget);
}

Future<void> _tapVolumeMerge(WidgetTester tester) async {
  final action = find.widgetWithText(OutlinedButton, '归并此范围');
  await _until(
    tester,
    () =>
        action.evaluate().length == 1 &&
        tester.widget<OutlinedButton>(action).onPressed != null,
  );
  await _tapOverview(tester, action);
}

Future<void> _closeVolumeModel(WidgetTester tester, String title) async {
  await _tap(tester, find.text('关闭'));
  await _until(
    tester,
    () =>
        find.widgetWithText(AppBar, title).evaluate().isEmpty &&
        find
            .widgetWithText(AlertDialog, '整书提要')
            .hitTestable()
            .evaluate()
            .isNotEmpty,
  );
}

void _expectRollupWire(String reviewed) {
  final payload = summaryFixturePayload(reviewed);
  expect(payload['coverage'], {
    'first': 1,
    'last': 15,
    'summarized': [1, 14],
    'unavailableCount': 1,
    'pendingCount': 0,
    'notIncludedCount': 12,
  });
  expect(
    (payload['segments'] as List).map((part) => [part['first'], part['last']]),
    [
      [1, 12],
      [13, 15],
    ],
  );
  expect((payload['sources'] as List).map((item) => item['id']), [
    '1.1',
    '14.2',
  ]);
  expect(reviewed, contains(summaryRollupEarly));
  expect(reviewed, contains(summaryRollupLate));
  expect(reviewed, isNot(contains(summaryLatePoint)));
  expect(reviewed, isNot(contains(summaryFuturePoint)));
}

Finder _volumeFinding(String text) => find.byWidgetPredicate(
  (item) => item is SelectableText && item.data == text,
);

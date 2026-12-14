part of 'phase_two_work_edition_test.dart';

const _changedStageChapter = '后来在这章手工改过原分支😊。';
const _changedStageSummary = '乙先抵达后来改写的码头';
const _stageForkName = '任务历史版本另存';

Future<void> _workStageTasksRoute(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-stage-task-native-');
  final requests = <int, String>{};
  final redoRequests = <int, String>{};
  final dbFile = File('${root.path}/stage.sqlite');
  AppServices open() => AppServices.scoped(
    root,
    AppDatabase(dbFile),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        final number = workStageFixtureChapter(request.jsonBody);
        final redo = requests.containsKey(number);
        final recorded = redo ? redoRequests : requests;
        expect(recorded.containsKey(number), isFalse);
        recorded[number] = request.jsonBody;
        return chatCompletionFixture(
          BookWorkStageFixture.reply(
            number,
            summary: redo && number == 2 ? _changedStageSummary : null,
          ),
        );
      },
    ),
  );

  var services = open();
  final beforeCounters = PerformanceCounters.enabled;
  final useInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
  const platform = MethodChannel('zero_player/platform');
  try {
    if (useInput) tester.testTextInput.register();
    if (Platform.isAndroid) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(platform, (
        call,
      ) async {
        if (call.method == 'isMetered') return false;
        throw MissingPluginException();
      });
    }
    await _prepareTrialShelf(services);
    final fixture = await BookWorkStageFixture.seed(services);
    await bindWorkStageFixture(services);
    await _openContinuityBranch(tester, fixture.work, branch: fixture.branch);
    await _openContinuityReport(tester);
    await _verifyInitialStageWave(tester, fixture, requests);
    await _tapActiveTrial(tester, '关闭');
    final book = fixture.work.book;
    final chapters = fixture.work.chapters;
    final id = (await BookWorkStageTasks(
      services.books.store,
    ).list(book, () {})).single.id;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    services = open();
    await _prepareTrialShelf(services);
    PerformanceCounters.enabled = true;
    final started = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _openDownloadsStageTab(tester, services);
    await _resumeDiskStage(tester, services, book, id, requests);
    final scope = BookChapterVariants(services.books, book, chapters[1]);
    final current = await _changeStageSource(scope, fixture.branch);
    await _reviewStageHistory(
      tester,
      services,
      book,
      id,
      scope,
      current,
      requests,
      redoRequests,
    );
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, started);
    debugPrintSynchronously(
      'ZP_WORK_STAGE_TASK_RESTART_AND_HISTORICAL_FORK_VERIFIED',
    );
  } catch (error, stack) {
    debugPrintSynchronously('ZP_STAGE_TASK_ROUTE_ERROR $error\n$stack');
    rethrow;
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    if (useInput) tester.testTextInput.unregister();
    if (Platform.isAndroid) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        platform,
        null,
      );
    }
    PerformanceCounters.enabled = beforeCounters;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _openDownloadsStageTab(
  WidgetTester tester,
  AppServices services,
) async {
  if (Platform.isAndroid) _resumeTrialFixture(tester);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: MediaLibraryHub(services: services, downloads: true),
      ),
    ),
  );
  await _tapActiveTrial(tester, '阅读助手任务');
  await _tap(tester, find.widgetWithText(Tab, '阶段写作'));
}

Future<void> _openTaskRow(
  WidgetTester tester,
  String progress, {
  bool redo = false,
}) async {
  final label = redo ? '阶段重做' : '阶段写作';
  await _tap(
    tester,
    find.widgetWithText(ListTile, '$label · 第 1–3 章 · $progress'),
  );
  await _tapActiveTrial(tester, '准备模型请求');
}

Future<void> _resumeDiskStage(
  WidgetTester tester,
  AppServices services,
  Book book,
  String id,
  Map<int, String> requests,
) async {
  await _openTaskRow(tester, '2/3 章已保存');
  await _until(tester, () => find.text('第 3 章的完整请求').evaluate().length == 1);
  expect(find.textContaining('阶段用量 2/2 次'), findsOneWidget);
  expect(find.text(BookWorkStageFixture.summaries[1]!), findsOneWidget);
  expect(requests.keys.toSet(), {1, 2});
  await _tapActiveTrial(tester, '调整任务用量上限');
  await _stageField(tester, '请求次数', '3');
  await _tapActiveTrial(tester, '保存上限');
  final reviewed = await _stageRequestJson(tester, 3);
  await _tapActiveTrial(tester, '确认本批生成');
  await _until(
    tester,
    () => find.text('采用所选章节').hitTestable().evaluate().length == 1,
  );
  expect(requests[3], reviewed);
  await _tapActiveTrial(tester, '关闭');
  final task = await BookWorkStageTasks(
    services.books.store,
  ).read(book, id, () {});
  expect(task.usedCalls, 3);
  expect(task.completed, {1, 2, 3});
  debugPrintSynchronously('ZP_WORK_STAGE_TASK_DISK_RESUMED');
}

Future<BookWorkBranch> _changeStageSource(
  BookChapterVariants scope,
  BookWorkBranch from,
) async {
  final token = CancellationToken();
  final old = await _taskReading(scope, from.id);
  final shown = (await old.read(scope.chapter, token)).body;
  final display = workDraftChapter(
    scope.book.id,
    scope.chapter.id,
    old.scope,
    shown,
  );
  return scope.adoptWorkDraft(
    branchId: from.id,
    edition: from.head!,
    token: token,
    anchor: display.anchor(scope.chapter.id, 0, shown.length),
    draft: _changedStageChapter,
  );
}

Future<BookWorkReading> _taskReading(
  BookChapterVariants scope,
  String branch,
) async {
  final selected = await scope.openWorkVersion(
    branch,
    null,
    CancellationToken(),
  );
  return BookWorkReading.fromWork(
    variants: scope,
    branch: selected.branch,
    revision: selected.revision,
    edition: selected.edition,
  );
}

Future<void> _reviewStageHistory(
  WidgetTester tester,
  AppServices services,
  Book book,
  String id,
  BookChapterVariants scope,
  BookWorkBranch current,
  Map<int, String> requests,
  Map<int, String> redoRequests,
) async {
  await _openTaskRow(tester, '3/3 章已保存');
  await _until(
    tester,
    () => find.textContaining('阶段稿待重审').evaluate().length == 1,
  );
  debugPrintSynchronously('ZP_STAGE_TASK_HISTORY_READY');
  await _tap(
    tester,
    await _revealStageControl(tester, find.byTooltip('对照第 2 章')),
  );
  await _tap(tester, find.widgetWithText(ChoiceChip, '当前分支版本'));
  expect(find.text(_changedStageChapter), findsOneWidget);
  await _tap(tester, find.widgetWithText(ChoiceChip, '任务所用版本'));
  expect(find.text(BookWorkContinuityFixture.funeralBody), findsOneWidget);
  await _tapActiveTrial(tester, '关闭对照');
  final tasks = BookWorkStageTasks(services.books.store);
  await _runSelectiveRedo(tester, tasks, book, id, redoRequests);

  await _openTaskRow(tester, '3/3 章已保存');
  await _chooseStageDraft(tester, 1);
  await _tapActiveTrial(tester, '从旧版本另存所选章节');
  await _stageField(tester, '全书分支名称', _stageForkName);
  await _tapActiveTrial(tester, '创建');
  await _tapActiveTrial(tester, '采用所选并保留待核对');
  await _until(
    tester,
    () => find.textContaining('阶段写作 · 第 1–3 章 · 已采用').evaluate().length == 1,
  );
  final token = CancellationToken();
  final branches = await scope.workBranches(token);
  expect(branches, contains(current));
  final fork = branches.singleWhere((item) => item.name == _stageForkName);
  final task = await tasks.read(book, id, () {});
  expect(task.adopted, (branch: fork.id, revision: fork.head!));
  expect(fork.fork?.revision, task.head);
  final saved = await _taskReading(scope, fork.id);
  expect(
    (await saved.read(saved.chapters.first, token)).body,
    BookWorkStageFixture.drafts[1],
  );
  final latest = await _taskReading(scope, current.id);
  expect((await latest.read(scope.chapter, token)).body, _changedStageChapter);
  expect(requests, hasLength(3));
}

Future<void> _runSelectiveRedo(
  WidgetTester tester,
  BookWorkStageTasks tasks,
  Book book,
  String id,
  Map<int, String> sent,
) async {
  await _tapActiveTrial(tester, '按当前版本重新准备');
  await _until(tester, () => find.text('核对阶段重做范围').evaluate().length == 1);
  expect(find.text('沿用 1 章 · 重做 2 章'), findsOneWidget);
  expect(find.text('第 1 章 · 沿用已保存稿'), findsOneWidget);
  expect(find.textContaining('章名或正文已变化'), findsOneWidget);
  expect(find.textContaining('所依赖的第 2 章需要重做'), findsOneWidget);
  await _tapActiveTrial(tester, '取消');
  expect(await tasks.list(book, () {}), hasLength(1));
  expect(sent, isEmpty);
  await _openTaskRow(tester, '3/3 章已保存');
  await _tapActiveTrial(tester, '按当前版本重新准备');
  await _tapActiveTrial(tester, '确认局部重做');
  final second = await _stageRequestJson(tester, 2);
  expect(workStageFixturePrompt(second), contains(_changedStageChapter));
  expect(find.text('第 1 章的完整请求'), findsNothing);
  expect(find.text('第 3 章的完整请求'), findsNothing);
  expect(sent, isEmpty);
  await _tapActiveTrial(tester, '确认本批生成');

  await _tapActiveTrial(tester, '准备下一批请求');
  final third = await _stageRequestJson(tester, 3);
  expect(
    workStageFixturePrompt(third),
    allOf(
      contains(BookWorkStageFixture.summaries[1]!),
      contains(_changedStageSummary),
      isNot(contains(BookWorkStageFixture.summaries[2]!)),
    ),
  );
  expect(sent, {2: second});
  await _tapActiveTrial(tester, '确认本批生成');
  await _until(
    tester,
    () => find.text('采用所选章节').hitTestable().evaluate().length == 1,
  );
  expect(sent, {2: second, 3: third});
  await _tapActiveTrial(tester, '关闭');
  final saved = (await tasks.list(
    book,
    () {},
  )).singleWhere((item) => item.redoFrom == id);
  expect(saved.completed, {1, 2, 3});
  expect(saved.usedCalls, 2);
  expect(saved.usedCharacters, second.length + third.length);

  await _openTaskRow(tester, '3/3 章已保存', redo: true);
  await _tap(
    tester,
    await _revealStageControl(tester, find.byTooltip('对照第 1 章')),
  );
  await _until(
    tester,
    () => find.text(BookWorkStageFixture.drafts[1]!).evaluate().length == 1,
  );
  await _tapActiveTrial(tester, '关闭对照');
  await _tapActiveTrial(tester, '关闭');
  expect(sent, hasLength(2));
  debugPrintSynchronously('ZP_WORK_STAGE_SELECTIVE_REDO_VERIFIED');
}

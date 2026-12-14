part of 'phase_two_work_edition_test.dart';

const _plannerOutline = '桥边后续计划';
typedef _PlannerAttempt = ({String body, String id, CancellationToken token});

Future<void> verifyAiWritingPlanner(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-ai-plan-');
  final requests = <int, String>{};
  final thirdAttempts = <_PlannerAttempt>[];
  final lateReply = Completer<String>();
  final services = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/workbench.sqlite')),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, id, token) async {
        token.check();
        final number = workStageFixtureChapter(request.jsonBody);
        if (number == 3) {
          thirdAttempts.add((body: request.jsonBody, id: id, token: token));
          if (thirdAttempts.length == 1) return lateReply.future;
        }
        expect(requests.containsKey(number), isFalse);
        requests[number] = request.jsonBody;
        return chatCompletionFixture(BookWorkStageFixture.reply(number));
      },
    ),
  );
  final previousCounters = PerformanceCounters.enabled;
  try {
    await _prepareTrialShelf(services);
    final fixture = await BookWorkStageFixture.seed(services);
    final target = await bindWorkStageFixture(services);
    final template = await _seedWorkbenchPrompts(services, fixture.work.book);
    await _openContinuityBranch(tester, fixture.work, branch: fixture.branch);
    PerformanceCounters.enabled = true;
    final network = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _createPlannerOutline(tester);
    await _tapPlannerRow(tester, _plannerOutline);
    expect(_plannerField(tester, '生成起始章'), '2');
    await _stageField(tester, '生成结束章', '3');
    await _chooseWorkbenchPrompt(tester, _pastRewriteTemplate);
    await _tapActiveTrial(tester, '下一步核对依赖');
    await _checkPlannerAdoptedChapters(tester);
    await _tapActiveTrial(tester, '确认范围与依赖');
    await _tapActiveTrial(tester, '同意此用途');
    await _tapActiveTrial(tester, '准备模型请求');
    await _pauseAiWritingPlanner(tester, requests);
    final store = BookWorkStageTasks(services.books.store);
    final before = (await store.list(fixture.work.book, () {})).single;
    expect(before.completed, {2});
    expect(before.scope.adoptedChapters, [1]);
    expect(before.template, template);
    await _revokeWritingChapter(
      tester,
      services.externalSharingPolicy,
      target,
      thirdAttempts,
      lateReply,
    );
    final paused = await store.read(fixture.work.book, before.id, () {});
    expect(paused.completed, {2});
    expect(paused.usedCalls, 2);
    expect(paused.adopted, isNull);
    await _resumeAiWritingPlanner(tester, requests);
    expect(thirdAttempts, hasLength(2));
    expect(thirdAttempts.last.id, thirdAttempts.first.id);
    expect(thirdAttempts.last.body, thirdAttempts.first.body);
    final after = await store.read(fixture.work.book, before.id, () {});
    expect(after.completed, {2, 3});
    expect(after.usedCalls, 3);
    expect(after.adopted?.branch, fixture.branch.id);
    final branch =
        (await fixture.work.variants(1).workBranches(fixture.work.token))
            .single;
    expect(branch.id, fixture.branch.id);
    expect(branch.count, fixture.branch.count + 3);
    await _tapPlannerRow(tester, _plannerOutline);
    expect(_plannerField(tester, '生成起始章'), '4');
    expect(_plannerField(tester, '查阅设定起始章'), '3');
    await _previewPlannerNextScope(tester);
    expect(requests.keys, [2, 3]);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, network);
    debugPrintSynchronously(
      'ZP_AI_WRITING_PLANNER_VERIFIED calls=3 completed=2 revoked=true '
      'lateSaved=false retryIdentity=true sameBranch=true next=4 network=0',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    if (!lateReply.isCompleted) lateReply.complete('');
    PerformanceCounters.enabled = previousCounters;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _revokeWritingChapter(
  WidgetTester tester,
  ExternalSharingPolicy policy,
  ExternalSharingTarget target,
  List<_PlannerAttempt> attempts,
  Completer<String> lateReply,
) async {
  await _openAiWritingTask(tester);
  final exact = await _stageRequestJson(tester, 3);
  await _tapActiveTrial(tester, '确认本批生成');
  await _until(tester, () => attempts.isNotEmpty);
  expect(attempts.single.body, exact);
  expect(attempts.single.token.isCancelled, isFalse);
  await policy.setConsent(target, false);
  await _until(
    tester,
    () =>
        attempts.single.token.isCancelled &&
        find.text('阶段稿准备与核对').hitTestable().evaluate().isEmpty,
  );
  lateReply.complete(chatCompletionFixture(BookWorkStageFixture.reply(3)));
  await tester.pump();
}

Future<void> _createPlannerOutline(WidgetTester tester) async {
  await _openAiWritingPlanner(tester);
  await _tapActiveTrial(tester, '新建提纲');
  await _stageField(tester, '提纲名称', _plannerOutline);
  await _stageField(tester, '提纲内容', '让甲乙在码头重逢，接着梳理印信交接。');
  await _tapActiveTrial(tester, '保存');
}

Future<void> _openAiWritingPlanner(WidgetTester tester) async {
  final entry = find.byTooltip('AI 工作台');
  await _until(tester, () => entry.hitTestable().evaluate().length == 1);
  await _tap(tester, entry);
  await _tapActiveTrial(tester, '多章写作');
}

Future<void> _checkPlannerAdoptedChapters(WidgetTester tester) async {
  await _tapPlannerRow(tester, '选择已采用的前文改写');
  await _stageField(tester, '按章号查找已采用的改写', '3');
  await _tap(tester, find.byTooltip('查找章节'));
  expect(find.text('请输入本次起始章之前、有采用稿的章号'), findsOneWidget);
  await _stageField(tester, '按章号查找已采用的改写', '1');
  await _tap(tester, find.byTooltip('查找章节'));
  await _tap(tester, find.byTooltip('查看第 1 章的变更'));
  await _until(
    tester,
    () => find
        .byWidgetPredicate(
          (widget) =>
              widget is SelectableText &&
              widget.data == BookWorkContinuityFixture.rescuedBody,
        )
        .evaluate()
        .isNotEmpty,
  );
  await _tapActiveTrial(tester, '确认前文变更');
}

Future<void> _previewPlannerNextScope(WidgetTester tester) async {
  await _tapActiveTrial(tester, '下一步核对依赖');
  await _tapPlannerRow(tester, '选择已采用的前文改写');
  for (final number in [3, 1, 2]) {
    final row = find.widgetWithText(CheckboxListTile, '带入第 $number 章的改写');
    final initial = number == 3;
    expect(tester.widget<CheckboxListTile>(row).value, initial);
    await _tap(tester, await _revealStageControl(tester, row));
    expect(tester.widget<CheckboxListTile>(row).value, !initial);
  }
  await _tapActiveTrial(tester, '确认前文变更');
  await _tapActiveTrial(tester, '确认范围与依赖');
  await _tapActiveTrial(tester, '准备模型请求');
  final prompt = workStageFixturePrompt(await _stageRequestJson(tester, 4));
  final material = prompt
      .split('\n')
      .singleWhere((line) => line.startsWith('{"startChapter":'));
  final earlier = (jsonDecode(material) as Map)['adoptedChanges'] as List;
  expect(earlier.map((change) => change['chapter']), [1, 2]);
  expect(earlier.first['after'], BookWorkContinuityFixture.rescuedBody);
  expect(earlier.last['after'], BookWorkStageFixture.drafts[2]);
  expect(prompt, isNot(contains(BookWorkStageFixture.drafts[3]!)));
  await _tapActiveTrial(tester, '关闭');
  debugPrintSynchronously(
    'ZP_AI_WRITING_ADOPTED_SCOPE_VERIFIED chapters=1,2 excluded=3 dispatch=0',
  );
}

Future<void> _tapPlannerRow(WidgetTester tester, String label) async {
  final row = find.widgetWithText(ListTile, label).hitTestable();
  await _until(tester, () => row.evaluate().length == 1);
  await _tap(tester, row);
}

String _plannerField(WidgetTester tester, String label) => tester
    .widget<TextField>(
      find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == label,
      ),
    )
    .controller!
    .text;

Future<void> _pauseAiWritingPlanner(
  WidgetTester tester,
  Map<int, String> requests,
) async {
  final exact = await _stageRequestJson(tester, 2);
  final prompt = workStageFixturePrompt(exact);
  expect(prompt, contains(BookWorkContinuityFixture.firstBody));
  expect(prompt, contains(BookWorkContinuityFixture.rescuedBody));
  expect(prompt, contains('"adoptedChanges"'));
  expect(prompt, contains(_pastRewriteInstruction));
  expect(prompt, isNot(contains(_activeRewriteInstruction)));
  expect(prompt, isNot(contains(BookWorkContinuityFixture.lateBody)));
  expect(requests, isEmpty);
  expect(find.text('第 3 章的完整请求'), findsNothing);
  await _tapActiveTrial(tester, '确认本批生成');
  await _until(tester, () => requests.length == 1);
  await _until(
    tester,
    () => find.text('准备下一批请求').hitTestable().evaluate().length == 1,
  );
  expect(requests, {2: exact});
  await _tapActiveTrial(tester, '关闭');
}

Future<void> _resumeAiWritingPlanner(
  WidgetTester tester,
  Map<int, String> requests,
) async {
  await _openAiWritingTask(tester, needsConsent: true);
  final exact = await _stageRequestJson(tester, 3);
  expect(
    workStageFixturePrompt(exact),
    contains(BookWorkStageFixture.summaries[2]!),
  );
  expect(workStageFixturePrompt(exact), contains(_pastRewriteInstruction));
  expect(
    workStageFixturePrompt(exact),
    contains(BookWorkContinuityFixture.rescuedBody),
  );
  expect(
    workStageFixturePrompt(exact),
    isNot(contains(_activeRewriteInstruction)),
  );
  expect(requests.keys, [2]);
  await _tapActiveTrial(tester, '确认本批生成');
  await _until(
    tester,
    () => find.text('采用所选章节').hitTestable().evaluate().length == 1,
  );
  expect(requests[3], exact);
  await _chooseStageDraft(tester, 2);
  await _chooseStageDraft(tester, 3);
  await _tapActiveTrial(tester, '采用所选章节');
  await _tapActiveTrial(tester, '采用所选并保留待核对');
  await _until(
    tester,
    () => find.text(_plannerOutline).hitTestable().evaluate().length == 1,
  );
}

Future<void> _openAiWritingTask(
  WidgetTester tester, {
  bool needsConsent = false,
}) async {
  await _openAiWritingPlanner(tester);
  await _tapPlannerRow(tester, '继续第 2–3 章任务');
  if (needsConsent) await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
}

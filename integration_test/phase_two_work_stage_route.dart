part of 'phase_two_work_edition_test.dart';

Future<void> _workStageRoute(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-work-stage-');
  final requests = <int, String>{};
  final started = Completer<void>();
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        final number = workStageFixtureChapter(request.jsonBody);
        expect(requests.containsKey(number), isFalse);
        requests[number] = request.jsonBody;
        if (number < 3) {
          if (requests.length == 2) started.complete();
          await started.future.timeout(const Duration(seconds: 12));
        }
        token.check();
        return chatCompletionFixture(BookWorkStageFixture.reply(number));
      },
    ),
  );
  const platform = MethodChannel('zero_player/platform');
  final beforeNetworkCounters = PerformanceCounters.enabled;
  final useInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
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
    final target = await bindWorkStageFixture(services);
    await _openContinuityBranch(tester, fixture.work, branch: fixture.branch);
    await _openContinuityReport(tester);
    debugPrintSynchronously('ZP_STAGE_OUTLINE_VISIBLE');
    PerformanceCounters.enabled = true;
    final calls = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _verifyInitialStageWave(tester, fixture, requests);
    await services.externalSharingPolicy.setConsent(target, false);
    await _until(
      tester,
      () => find.text('阶段稿准备与核对').hitTestable().evaluate().isEmpty,
    );
    final variants = fixture.work.variants(1);
    expect(await variants.workBranches(fixture.work.token), [fixture.branch]);
    await _reviewAndAdoptStage(tester, fixture, requests);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, calls);
    debugPrintSynchronously('ZP_WORK_STAGE_BUDGET_CAUSAL_ADOPTION_VERIFIED');
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    if (useInput) tester.testTextInput.unregister();
    if (Platform.isAndroid) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        platform,
        null,
      );
    }
    PerformanceCounters.enabled = beforeNetworkCounters;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _verifyInitialStageWave(
  WidgetTester tester,
  BookWorkStageFixture fixture,
  Map<int, String> sent,
) async {
  await _configureStageFromOutline(tester, requests: 2);
  debugPrintSynchronously('ZP_STAGE_FIRST_REQUESTS_READY');
  final exact = {
    for (final number in [1, 2])
      number: await _stageRequestJson(tester, number),
  };
  for (final body in exact.values) {
    final prompt = workStageFixturePrompt(body);
    expect(prompt, contains(BookWorkStageFixture.name));
    expect(prompt, contains('"dependencies":[]'));
    expect(prompt, isNot(contains(BookWorkContinuityFixture.lateBody)));
  }
  expect(sent, isEmpty);
  expect(find.text('第 3 章的完整请求'), findsNothing);
  await _tapActiveTrial(tester, '确认本批生成');
  await _tapActiveTrial(tester, '准备下一批请求');
  debugPrintSynchronously('ZP_STAGE_INDEPENDENT_REQUESTS_FINISHED');
  final dependent = await _stageRequestJson(tester, 3);
  expect(
    workStageFixturePrompt(dependent),
    contains(BookWorkStageFixture.summaries[1]!),
  );
  expect(
    workStageFixturePrompt(dependent),
    contains(BookWorkStageFixture.summaries[2]!),
  );
  expect(find.textContaining('本批当前不可执行'), findsOneWidget);
  final blocked = tester.widget<FilledButton>(
    find.widgetWithText(FilledButton, '确认本批生成'),
  );
  expect(blocked.onPressed, isNull);
  expect(sent, exact);
  final variants = fixture.work.variants(1);
  expect(await variants.workBranches(fixture.work.token), [fixture.branch]);
}

Future<void> _reviewAndAdoptStage(
  WidgetTester tester,
  BookWorkStageFixture fixture,
  Map<int, String> sent,
) async {
  await _configureStageFromOutline(tester, requests: 3);
  debugPrintSynchronously('ZP_STAGE_REOPENED_AFTER_REVOCATION');
  await _tapActiveTrial(tester, '读取已保存阶段稿');
  await _tapActiveTrial(tester, '准备下一批请求');
  final exact = await _stageRequestJson(tester, 3);
  final prompt = workStageFixturePrompt(exact);
  expect(prompt, isNot(contains(BookWorkContinuityFixture.lateBody)));
  expect(prompt, isNot(contains(BookWorkStageFixture.drafts[1]!)));
  expect(sent.keys.toSet(), {1, 2});
  await _tapActiveTrial(tester, '确认本批生成');
  await _until(
    tester,
    () => find.text('采用所选章节').hitTestable().evaluate().length == 1,
  );
  expect(sent[3], exact);
  expect(find.textContaining('与锁定设定可能冲突'), findsOneWidget);
  expect(find.text(BookWorkStageFixture.unresolved), findsOneWidget);
  await _tap(
    tester,
    await _revealStageControl(tester, find.byTooltip('对照第 1 章')),
  );
  await _until(
    tester,
    () => find.text(BookWorkStageFixture.drafts[1]!).evaluate().isNotEmpty,
  );
  await _tap(tester, find.widgetWithText(ChoiceChip, '原作底本'));
  expect(find.text(BookWorkContinuityFixture.firstBody), findsOneWidget);
  await _tapActiveTrial(tester, '关闭对照');
  await _chooseStageDraft(tester, 3);
  expect(
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '采用所选章节'))
        .onPressed,
    isNull,
  );
  await _chooseStageDraft(tester, 1);
  await _chooseStageDraft(tester, 2);
  await _tapActiveTrial(tester, '采用所选章节');
  await _tapActiveTrial(tester, '采用所选并保留待核对');
  await _until(
    tester,
    () =>
        _viewport(tester)?.text.contains(BookWorkStageFixture.drafts[1]!) ??
        false,
  );
  await _assertSavedStage(fixture);
}

Future<void> _configureStageFromOutline(
  WidgetTester tester, {
  required int requests,
}) async {
  await _revealContinuityNote(tester, find.text(BookWorkStageFixture.name));
  await _tapActiveTrial(tester, '按提纲生成阶段稿');
  debugPrintSynchronously('ZP_STAGE_SCOPE_OPEN');
  await _stageField(tester, '生成结束章', '3');
  await _stageField(tester, '本次请求次数上限', '$requests');
  await _tapActiveTrial(tester, '下一步核对依赖');
  await _stageField(tester, '第 2 章依赖', '');
  await _stageField(tester, '第 3 章依赖', '1,2');
  await _tapActiveTrial(tester, '确认范围与依赖');
  debugPrintSynchronously('ZP_STAGE_SCOPE_CONFIRMED');
  await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
}

Future<void> _stageField(WidgetTester tester, String name, String value) async {
  await _changeTxtField(tester, name, value);
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump(const Duration(milliseconds: 250));
}

Future<void> _chooseStageDraft(WidgetTester tester, int number) async {
  final checkbox = find.byWidgetPredicate(
    (widget) => widget is Checkbox && widget.semanticLabel == '选择第 $number 章',
  );
  await _tap(tester, await _revealStageControl(tester, checkbox));
}

Future<Finder> _revealStageControl(WidgetTester tester, Finder finder) async {
  await _until(
    tester,
    () => finder.evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 250));
  return finder;
}

Future<String> _stageRequestJson(WidgetTester tester, int number) async {
  final heading = find.text('第 $number 章的完整请求');
  await _tap(tester, await _revealStageControl(tester, heading));
  final tile = find.ancestor(of: heading, matching: find.byType(ExpansionTile));
  final payload = find.descendant(
    of: tile,
    matching: find.byType(SelectableText),
  );
  await _until(tester, () => payload.evaluate().length == 1);
  final json = tester.widget<SelectableText>(payload).data!;
  await _tap(tester, await _revealStageControl(tester, heading));
  return json;
}

Future<void> _assertSavedStage(BookWorkStageFixture fixture) async {
  final token = fixture.work.token;
  final branch = (await fixture.work.variants(1).workBranches(token)).single;
  expect(branch.count, fixture.branch.count + 3);
  final reading = await fixture.work.reading(branch);
  for (final item in BookWorkStageFixture.drafts.entries) {
    expect(
      (await reading.read(fixture.work.at(item.key), token)).body,
      item.value,
    );
  }
  expect(
    (await reading.read(fixture.work.at(4), token)).body,
    BookWorkContinuityFixture.lateBody,
  );
  final notes = await reading.storyIndex(1, 1, token);
  expect(
    notes.notes
        .singleWhere(
          (item) => item.entry.content == BookWorkStageFixture.locked,
        )
        .entry
        .locked,
    isTrue,
  );
  final reviews = await reading.storyIndex(3, 3, token);
  expect(
    reviews.notes
        .singleWhere((item) => item.entry.subject == '阶段一致性待核对')
        .entry
        .content,
    contains(BookWorkStageFixture.unresolved),
  );
}

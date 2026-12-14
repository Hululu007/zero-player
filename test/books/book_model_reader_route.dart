part of 'book_reading_selection_test.dart';

void _registerWorkbenchTests() {
  testWidgets(
    'workbench restores edits when switching rewrite workflows',
    _workbenchWorkflowDrafts,
  );
  testWidgets(
    'workbench remembers distinct question and rewrite scopes',
    _workbenchActionScopes,
  );
  for (final models in [true, false]) {
    testWidgets(
      'workbench keeps the rewrite draft after editing ${models ? 'models' : 'prompts'}',
      (tester) => _returnToWorkbench(tester, models: models),
    );
  }
}

Future<MobileAppFixture> _enterNovelWorkbench(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final policy = fixture.services.externalSharingPolicy;
  await tester.runAsync(policy.load);
  expect(policy.consents, isEmpty);
  final (book, chapter) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  await _mountNovel(tester, fixture, book, chapter);
  final workbench = find.byTooltip('AI 工作台');
  if (workbench.hitTestable().evaluate().isEmpty) {
    await tester.tap(find.byTooltip('阅读菜单'));
    await tester.pumpAndSettle();
  }
  await tester.tap(workbench);
  await tester.pumpAndSettle();
  return fixture;
}

Future<void> _workbenchWorkflowDrafts(WidgetTester tester) async {
  final fixture = await _enterNovelWorkbench(tester);
  final input = find.widgetWithText(TextField, '直接描述你想怎么改');
  Future<void> choose(String from, String to) async {
    await tester.ensureVisible(find.text(from).first);
    await tester.tap(find.text(from).hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text(to).hitTestable());
    await tester.pumpAndSettle();
  }

  const custom = '铜铃先响，守门人再进门。';
  const polish = '请把对话改得口语一点。';
  await tester.enterText(input, custom);
  await choose('自定义', '语言润色');
  expect(tester.widget<TextField>(input).controller!.text, startsWith('润色'));
  await tester.enterText(input, polish);
  await choose('语言润色', '情节重构');
  await tester.enterText(input, '');
  await choose('情节重构', '自定义');
  expect(tester.widget<TextField>(input).controller!.text, custom);
  await choose('自定义', '语言润色');
  expect(tester.widget<TextField>(input).controller!.text, polish);
  await choose('语言润色', '情节重构');
  expect(tester.widget<TextField>(input).controller!.text, isEmpty);
  expect(fixture.services.externalSharingPolicy.consents, isEmpty);
}

Future<void> _workbenchActionScopes(WidgetTester tester) async {
  final fixture = await _enterNovelWorkbench(tester);
  final here = find.widgetWithText(ChoiceChip, '当前位置');
  final chapter = find.widgetWithText(ChoiceChip, '本章正文');
  Future<void> press(Finder target) async {
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  await press(here);
  await press(find.text('问答'));
  expect(tester.widget<ChoiceChip>(here).selected, isTrue);
  await press(chapter);
  await press(find.text('改写'));
  expect(tester.widget<ChoiceChip>(here).selected, isTrue);
  await press(find.text('问答'));
  expect(tester.widget<ChoiceChip>(chapter).selected, isTrue);
  expect(fixture.services.externalSharingPolicy.consents, isEmpty);
}

Future<void> _returnToWorkbench(
  WidgetTester tester, {
  required bool models,
}) async {
  final fixture = await _enterNovelWorkbench(tester);
  final policy = fixture.services.externalSharingPolicy;
  const draft = '保留守门人和铜铃，改用第一人称。';
  final input = find.widgetWithText(TextField, '直接描述你想怎么改');
  await tester.enterText(input, draft);
  final scope = find.widgetWithText(ChoiceChip, '当前位置');
  await tester.ensureVisible(scope);
  await tester.tap(scope);
  await tester.pumpAndSettle();
  if (models) {
    await tester.tap(find.byTooltip('本书模型用途'));
  } else {
    await tester.tap(find.text('提示词'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('改写提示词和历史版本'));
  }
  await fixture.waitFor(
    tester,
    () => find.text(models ? 'AI 翻译' : '本书提示词').evaluate().isNotEmpty,
  );
  await tester.pumpAndSettle();
  await tester.pageBack();
  await tester.pumpAndSettle();
  expect(find.text('AI 工作台'), findsOneWidget);
  if (!models) {
    expect(find.text('改写提示词和历史版本').hitTestable(), findsOneWidget);
    await tester.tap(find.text('改写'));
    await tester.pumpAndSettle();
  }
  expect(tester.widget<TextField>(input).controller!.text, draft);
  expect(tester.widget<ChoiceChip>(scope).selected, isTrue);
  expect(policy.consents, isEmpty);
  await tester.tap(find.byTooltip('本书模型用途'));
  await fixture.waitFor(tester, () => find.text('AI 翻译').evaluate().isNotEmpty);
  await tester.runAsync(
    () => fixture.services.books.readingCleanup.save([
      const ReadingCleanupRule(text: 'tail'),
    ]),
  );
  await fixture.waitFor(
    tester,
    () => find.text('当前章节的阅读权限已变化').hitTestable().evaluate().isNotEmpty,
  );
  expect(find.text('AI 翻译'), findsNothing);
  expect(find.text(draft), findsNothing);
  expect(find.text('生成改写'), findsNothing);
}

Future<void> _configuredModelReaderRoute(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final (book, chapter) = (await tester.runAsync(() => _saveNovel(fixture)))!;
  final services = fixtureModelStore(fixture.services.db);
  final bindings = ModelSceneBindings(services);
  final endpoint = Uri.parse('https://book-model.example:8443/preview/v1');
  final profile = (await tester.runAsync(() async {
    final defaults = await saveFixtureModel(
      services,
      label: '默认读者服务',
      endpoint: Uri.https('default-model.example', '/v1'),
    );
    await bindings.assign(
      scene: ModelScene.translation,
      previous: await bindings.load(() {}),
      mode: ModelBindingMode.service,
      service: defaults,
      check: () {},
    );
    return saveFixtureModel(
      services,
      label: '本书选区服务',
      endpoint: endpoint,
      model: 'local-fixture-model',
    );
  }))!;
  await _mountNovel(tester, fixture, book, chapter);
  await _selectBookModel(tester, fixture);

  final counterState = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = counterState);
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  final viewport = tester.widget<ReaderViewport>(find.byType(ReaderViewport));
  final start = viewport.text.lastIndexOf(_quote);
  await _openSelection(tester, viewport.text, start, start + _quote.length);
  await fixture.waitFor(
    tester,
    () => find.text('检查模型授权').evaluate().isNotEmpty,
  );
  await tester.tap(find.text('检查模型授权'));
  final consent = find.widgetWithText(FilledButton, '同意此用途');
  await fixture.waitFor(tester, () => consent.evaluate().isNotEmpty);
  expect(find.text('选区原文 ${_quote.length} 个 UTF-16 单元'), findsOneWidget);
  expect(find.text('本书选区服务'), findsOneWidget);
  expect(
    tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((item) => item.data),
    contains(endpoint.toString()),
  );
  final policy = fixture.services.externalSharingPolicy;
  expect(policy.consents, isEmpty);
  await tester.tap(consent);
  await fixture.waitFor(
    tester,
    () => find.text('读者同意和适用的监管批准已满足').evaluate().isNotEmpty,
  );
  final target = policy.consents.single;
  expect(target.serviceId, profile.id);
  expect(target.origin, endpoint.origin);
  expect(target.purpose, ExternalSharingPurpose.translation);
  await tester.runAsync(() => policy.setConsent(target, false));
  await fixture.waitFor(tester, () => consent.evaluate().isNotEmpty);
  expect(policy.consents, isEmpty);
  expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
  expect(tester.takeException(), isNull);
}

Future<void> _selectBookModel(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await _openTranslationItem(tester, '本书模型用途');
  final translation = find.widgetWithText(ListTile, 'AI 翻译');
  await fixture.waitFor(tester, () => translation.evaluate().isNotEmpty);
  expect(find.textContaining('沿用默认 · 默认读者服务'), findsOneWidget);
  await tester.tap(translation);
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, '本书选区服务'));
  await fixture.waitFor(
    tester,
    () => find
        .text('本书选区服务 · local-fixture-model · 推理强度 服务默认 · 已选择配置')
        .evaluate()
        .isNotEmpty,
  );
  await tester.tap(find.byType(BackButton).last);
  await tester.pumpAndSettle();
}

Future<void> _configuredRequestReaderRoute(WidgetTester tester) async {
  final seen = <OpenAiChatRequest>[];
  final assistant = BookConfiguredAssistant(
    completeLocally: (request, _, token) async {
      token.check();
      seen.add(request);
      return chatCompletionFixture(
        seen.length == 1
            ? '双生词的译文🙂'
            : citedQuestionFixture([
                {
                  'kind': 'source',
                  'text': '第二处原文提到了 Twin。',
                  'quote': _quote,
                  'occurrence': 1,
                },
              ]),
      );
    },
  );
  final fixture = await _startConfiguredReader(tester, assistant);
  final old = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = old);
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;

  await _openConfiguredSelection(tester, fixture, ModelScene.translation);
  await _tapModelAction(tester, fixture, '预览请求');
  await _waitForModelAction(tester, fixture, '确认执行一次');
  expect(seen, isEmpty);
  await _tapModelAction(tester, fixture, '关闭');
  await tester.pumpAndSettle();
  expect(seen, isEmpty);

  await _openConfiguredSelection(tester, fixture, ModelScene.translation);
  await _tapModelAction(tester, fixture, '预览请求');
  final review = await _waitForModelAction(tester, fixture, '确认执行一次');
  final payload = find.text('查看完整请求内容');
  await tester.ensureVisible(payload);
  await tester.tap(payload);
  await tester.pumpAndSettle();
  expect(_selectableModelText(tester), anyElement(contains(_quote)));
  expect(
    _selectableModelText(tester),
    contains('https://configured.example/v1/chat/completions'),
  );
  await tester.tap(review);
  await fixture.waitFor(
    tester,
    () => _selectableModelText(tester).contains('双生词的译文🙂'),
  );
  expect(seen, hasLength(1));
  expect(seen.single.jsonBody, contains(_quote));
  await _tapModelAction(tester, fixture, '预览请求');
  await _tapModelAction(tester, fixture, '读取已保存结果');
  await fixture.waitFor(
    tester,
    () => _selectableModelText(tester).contains('双生词的译文🙂'),
  );
  expect(seen, hasLength(1));
  await _tapModelAction(tester, fixture, '关闭');
  await tester.pumpAndSettle();

  final range = await _openConfiguredSelection(
    tester,
    fixture,
    ModelScene.question,
  );
  await tester.enterText(find.byType(TextField), '第二处看到了什么？');
  await _tapModelAction(tester, fixture, '预览请求');
  await _tapModelAction(tester, fixture, '确认执行一次');
  await fixture.waitFor(
    tester,
    () => _selectableModelText(tester).contains('第二处原文提到了 Twin。'),
  );
  expect(seen, hasLength(2));
  expect(seen.last.jsonBody, contains('第二处看到了什么？'));
  await _tapModelAction(tester, fixture, '查看原文出处');
  final reader = find.byType(ReaderViewport);
  await fixture.waitFor(
    tester,
    () => tester.widget<ReaderViewport>(reader).highlight == range,
  );
  expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
  expect(tester.takeException(), isNull);
}

Future<void> _configuredRequestBackground(WidgetTester tester) async {
  final response = Completer<String>();
  CancellationToken? running;
  var calls = 0;
  final assistant = BookConfiguredAssistant(
    completeLocally: (_, _, token) {
      calls++;
      if (calls == 2) return Future.value(chatCompletionFixture('续跑结果'));
      running = token;
      return response.future;
    },
  );
  final fixture = await _startConfiguredReader(tester, assistant);
  await _openConfiguredSelection(tester, fixture, ModelScene.translation);
  await _tapModelAction(tester, fixture, '预览请求');
  await _tapModelAction(tester, fixture, '确认执行一次');
  await fixture.waitFor(tester, () => running != null);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
  await fixture.waitFor(tester, () => running!.isCancelled);
  response.complete(chatCompletionFixture('已暂停的迟到结果'));
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await _tapModelAction(tester, fixture, '预览请求');
  await _waitForModelAction(tester, fixture, '确认重试一次');
  expect(find.text('上次结果未知，重试可能再次计费'), findsOneWidget);
  expect(_selectableModelText(tester), isNot(contains('已暂停的迟到结果')));
  expect(calls, 1);
  await _tapModelAction(tester, fixture, '确认重试一次');
  await fixture.waitFor(
    tester,
    () => _selectableModelText(tester).contains('续跑结果'),
  );
  expect(calls, 2);
}

Future<MobileAppFixture> _startConfiguredReader(
  WidgetTester tester,
  BookConfiguredAssistant assistant,
) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  final fixture = MobileAppFixture();
  await tester.runAsync(
    () => fixture.initialize(configuredAssistant: assistant),
  );
  addTearDown(() => fixture.finish(tester));
  final (book, chapter) = (await tester.runAsync(() async {
    final saved = await _saveNovel(fixture);
    final services = fixtureModelStore(fixture.services.db);
    final bindings = ModelSceneBindings(services);
    final profile = await saveFixtureModel(
      services,
      label: '选区配置夹具',
      endpoint: Uri.https('configured.example', '/v1'),
    );
    for (final scene in [ModelScene.translation, ModelScene.question]) {
      await bindings.assign(
        scene: scene,
        previous: await bindings.load(() {}),
        mode: ModelBindingMode.service,
        service: profile,
        check: () {},
      );
    }
    return saved;
  }))!;
  await _mountNovel(tester, fixture, book, chapter);
  return fixture;
}

Future<TextRange> _openConfiguredSelection(
  WidgetTester tester,
  MobileAppFixture fixture,
  ModelScene scene,
) async {
  final reader = find.byType(ReaderViewport);
  final text = tester.widget<ReaderViewport>(reader).text;
  final start = text.lastIndexOf(_quote);
  final end = start + _quote.length;
  await _openSelection(tester, text, start, end);
  await _tapModelAction(tester, fixture, '检查模型授权');
  if (scene == ModelScene.question) {
    final uses = find.byType(DropdownButtonFormField<ModelScene>);
    await fixture.waitFor(
      tester,
      () => uses.hitTestable().evaluate().length == 1,
    );
    await tester.tap(uses);
    await tester.pumpAndSettle();
    await tester.tap(find.text('阅读问答').last);
    await tester.pumpAndSettle();
  }
  final consent = find.text('同意此用途').hitTestable();
  final prepare = find.text('准备模型请求').hitTestable();
  await fixture.waitFor(
    tester,
    () => consent.evaluate().isNotEmpty || prepare.evaluate().isNotEmpty,
  );
  if (consent.evaluate().isNotEmpty) await tester.tap(consent);
  await _tapModelAction(tester, fixture, '准备模型请求');
  await _waitForModelAction(tester, fixture, '预览请求');
  return TextRange(start: start, end: end);
}

List<String?> _selectableModelText(WidgetTester tester) => tester
    .widgetList<SelectableText>(find.byType(SelectableText))
    .map((item) => item.data)
    .toList();

Future<Finder> _waitForModelAction(
  WidgetTester tester,
  MobileAppFixture fixture,
  String label,
) async {
  final action = find.text(label).hitTestable();
  await fixture.waitFor(tester, () => action.evaluate().length == 1);
  return action;
}

Future<void> _tapModelAction(
  WidgetTester tester,
  MobileAppFixture fixture,
  String label,
) async {
  final text = await _waitForModelAction(tester, fixture, label);
  final active = find
      .ancestor(
        of: text,
        matching: find.byWidgetPredicate(
          (item) => item is ButtonStyleButton && item.onPressed != null,
        ),
      )
      .hitTestable();
  await fixture.waitFor(tester, () => active.evaluate().length == 1);
  await tester.tap(active);
  await tester.pump();
}

part of 'phase_two_work_edition_test.dart';

const _firstWorkbenchBody = '纸船停在石桥下。\n\n守门人把码头的灯点亮。';
const _secondWorkbenchBody = '守门人想起昨天的纸船。\n\n他推开了码头的小门。';
const _firstWorkbenchDraft = '铜铃悬在石桥下。\n\n守门人点亮了码头的灯。';
const _workbenchRepeatedQuote = '铜铃响了🙂';
const _secondWorkbenchDraft =
    '守门人听见$_workbenchRepeatedQuote。\n\n'
    '他推开了码头的小门，$_workbenchRepeatedQuote。';
const _workbenchQuestion = '守门人听到了什么？';
const _workbenchFollowUp = '开门之后又听到了什么？';
const _workbenchBranch = '石桥试写分支';
const _pastRewriteTemplate = '保留叙述视角';
const _pastRewriteInstruction = '始终保留叙述视角和说话者的身份。';
const _activeRewriteInstruction = '保留原来的时间顺序。';
const _firstDirection = '把本章的纸船改成铜铃。保留石桥、守门人和码头，直接以两段正文输出，每段十到二十个字。';
const _unusedPolishDraft = '只润色对话，保留原作中的纸船。';
const _workbenchDefaultModel = 'trial-fixture';
const _workbenchBookModel = 'edition-rewrite-fixture';
const _workbenchBookModelLabel = '本书衔接模型';

Future<void> verifyAiWorkbench(
  WidgetTester tester, {
  required bool live,
}) async {
  final root = await Directory.systemTemp.createTemp('zero-ai-workbench-');
  final fixtureRequests = <String>[];
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    enableModelTransport: live,
    configuredBookAssistant: live
        ? null
        : BookConfiguredAssistant(
            completeLocally: (request, _, token) async {
              token.check();
              fixtureRequests.add(request.jsonBody);
              return chatCompletionFixture(switch (fixtureRequests.length) {
                1 => _firstWorkbenchDraft,
                2 => _secondWorkbenchDraft,
                3 => _firstWorkbenchAnswer(),
                4 => _secondWorkbenchAnswer(),
                _ => _crossChapterAnswer(1, '铜铃悬在石桥下。', 1),
              });
            },
          ),
  );
  final counters = PerformanceCounters.enabled;
  try {
    await _prepareTrialShelf(services);
    final (book, chapters) = await _seedBook(
      services,
      firstBody: _firstWorkbenchBody,
      secondBody: _secondWorkbenchBody,
      withWork: false,
    );
    await _bindWorkbenchTrial(services, live);
    if (!live) await _seedWorkbenchPrompts(services, book);
    PerformanceCounters.enabled = true;
    int requests() => PerformanceCounters.snapshot()['network.started'] ?? 0;
    final began = requests();
    await _pumpAiWorkbenchShelf(tester, services);
    final (first, second) = await _rewriteWorkbenchChapters(
      tester,
      services,
      book,
      chapters,
      live: live,
    );
    if (live) {
      expect(requests() - began, 2);
    } else {
      expect(fixtureRequests, [first, second]);
      expect(_guideMessage(first), contains(_firstDirection));
      expect(first, isNot(contains(_unusedPolishDraft)));
      expect(second, isNot(contains(_unusedPolishDraft)));
      debugPrintSynchronously(
        'ZP_AI_WORKFLOW_VERIFIED custom=true discardedDraftSent=false',
      );
      await _verifyWorkbenchQuestion(tester, services: services);
      expect(fixtureRequests, hasLength(4));
      for (final wire in fixtureRequests.skip(2)) {
        final request = jsonDecode(wire) as Map;
        expect(request['model'], _workbenchDefaultModel);
        expect(request.containsKey('reasoning_effort'), isFalse);
      }
      final firstQuestion = _workbenchQuestionMaterial(fixtureRequests[2]);
      final following = _workbenchQuestionMaterial(fixtureRequests[3]);
      expect(firstQuestion.containsKey('history'), isFalse);
      expect(following['sourceText'], _secondWorkbenchDraft);
      expect(
        (following['history'] as List).single['question'],
        _workbenchQuestion,
      );
      await _verifyAdoptedCrossChapterQuestion(tester);
      await _verifyAdoptedQuestionSearch(tester);
      expect(fixtureRequests, hasLength(5));
      await _verifyWorkbenchBranches(tester);
      expect(requests(), began);
    }
    debugPrintSynchronously(
      'ZP_AI_WORKBENCH_VERIFIED live=$live branches=1 revisions=2 priorAdoption=true',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    PerformanceCounters.enabled = counters;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _pumpAiWorkbenchShelf(WidgetTester tester, AppServices services) =>
    tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BooksPage(
            services: services,
            kind: BookKind.text,
            initialTab: 1,
          ),
        ),
      ),
    );

Future<(String, String)> _rewriteWorkbenchChapters(
  WidgetTester tester,
  AppServices services,
  Book book,
  List<BookChapter> chapters, {
  required bool live,
}) async {
  await _tap(tester, find.text(book.title));
  await _tap(tester, find.widgetWithText(OutlinedButton, 'AI 工作台'));
  await _setWorkbenchDirection(
    tester,
    _firstDirection,
    continueToNext: true,
    template: live ? null : _pastRewriteTemplate,
    beforeGenerate: live
        ? null
        : () => _chooseBookRewriteModel(tester, services, book),
  );
  final first = await _runWorkbenchRequest(tester, live: live, first: true);
  expect(_guideMessage(first), contains(_firstWorkbenchBody));
  expect(_guideMessage(first), isNot(contains(_secondWorkbenchBody)));
  if (!live) {
    expect(_guideMessage(first), contains(_pastRewriteInstruction));
    expect(_guideMessage(first), isNot(contains(_activeRewriteInstruction)));
  }
  await _adoptWorkbenchDraft(tester, create: true);
  final variants = BookChapterVariants(services.books, book, chapters.first);
  final branch = (await variants.workBranches(CancellationToken())).single;
  expect(branch.name, _workbenchBranch);
  expect(branch.count, 1);
  await _until(
    tester,
    () =>
        find.text('AI 工作台').hitTestable().evaluate().isNotEmpty &&
        find.text('第 2 章').hitTestable().evaluate().isNotEmpty,
  );
  await _setWorkbenchDirection(
    tester,
    '根据上一章的已采用正文，改掉对旧物件的回忆。'
    '必须保留新物件铜铃和小门的行动，直接输出不超过六十字的正文。',
    continueToNext: false,
    template: live ? null : '使用内置提示词',
    reviewAdopted: !live,
  );
  final second = await _runWorkbenchRequest(tester, live: live);
  expect(_guideMessage(second), contains(_secondWorkbenchBody));
  if (!live) {
    expect(_guideMessage(second), isNot(contains(_pastRewriteInstruction)));
    expect(_guideMessage(second), isNot(contains(_activeRewriteInstruction)));
    debugPrintSynchronously('ZP_AI_REWRITE_EXPLICIT_TEMPLATE_VERIFIED');
  }
  final material = _guideMessage(second).split('\n').last;
  final previous =
      ((jsonDecode(material) as Map)['adoptedChanges'] as List).single as Map;
  expect(previous['chapter'], 1);
  expect(previous['before'], contains('纸船'));
  expect(previous['after'], contains('铜铃'));
  await _adoptWorkbenchDraft(tester);
  await _until(tester, () {
    final reader = find.byType(BookReaderPage).hitTestable();
    return reader.evaluate().length == 1 &&
        tester
                .widget<BookReaderPage>(reader)
                .workReading
                ?.label
                .endsWith('版本 2') ==
            true;
  });
  final current = (await variants.workBranches(CancellationToken())).single;
  expect(current.id, branch.id);
  expect(current.count, 2);
  final edition = await variants.workEdition(
    current.id,
    current.head!,
    CancellationToken(),
  );
  expect(edition.changed.map((chapter) => chapter.chapter.id).toSet(), {
    chapters.first.id,
    chapters.last.id,
  });
  expect(
    (await BookReadingSnapshotReader(
      services.books,
    ).readLocal(book, chapters.first, CancellationToken())).body,
    _firstWorkbenchBody,
  );
  return (first, second);
}

Future<String> _seedWorkbenchPrompts(AppServices services, Book book) async {
  const purpose = BookAssistantPurpose.creative;
  final store = BookPromptTemplates.forBook(services.books.store, book);
  final past = BookPromptTemplate(
    purpose: purpose,
    name: _pastRewriteTemplate,
    placement: BookPromptPlacement.insert,
    section: BookPromptSection.style,
    instructions: _pastRewriteInstruction,
  );
  final history = await store.save(
    template: past,
    previous: await store.load(purpose, () {}),
    check: () {},
  );
  await store.save(
    template: BookPromptTemplate(
      purpose: purpose,
      name: '生效版本',
      placement: BookPromptPlacement.append,
      instructions: _activeRewriteInstruction,
    ),
    previous: history,
    check: () {},
  );
  return past.id;
}

Future<void> _bindWorkbenchTrial(AppServices services, bool live) async {
  if (!live) {
    await _bindTrialService(services);
    final binding = ModelSceneBindings(services.modelServices);
    final profile = (await services.modelServices.list()).single;
    await binding.assign(
      scene: ModelScene.rewrite,
      previous: await binding.load(() {}),
      mode: ModelBindingMode.service,
      service: profile,
      reasoning: ModelReasoningEffort.low,
      check: () {},
    );
    await binding.assign(
      scene: ModelScene.question,
      previous: await binding.load(() {}),
      mode: ModelBindingMode.service,
      service: profile,
      check: () {},
    );
    return;
  }
  final service = await _saveWorkbenchLiveService(services);
  final keyBytes = await services.modelServices.readSecret(service);
  try {
    final ids = await const ModelServiceCatalog().load(
      service.endpoint,
      keyBytes,
      CancellationToken(),
      require: services.modelServices.authorize,
    );
    expect(ids, contains(service.model));
    debugPrintSynchronously(
      'ZP_AI_PROVIDER_CATALOG_VERIFIED models=${ids.length}',
    );
  } finally {
    keyBytes.fillRange(0, keyBytes.length, 0);
  }
  final binding = ModelSceneBindings(services.modelServices);
  await binding.assign(
    scene: ModelScene.rewrite,
    previous: await binding.load(() {}),
    mode: ModelBindingMode.service,
    service: service,
    reasoning: ModelReasoningEffort.low,
    check: () {},
  );
}

Future<void> _chooseBookRewriteModel(
  WidgetTester tester,
  AppServices services,
  Book book,
) async {
  await services.modelServices.save(
    label: _workbenchBookModelLabel,
    protocol: ModelServiceProtocol.openAiCompatible,
    endpoint: _trialEndpoint,
    model: _workbenchBookModel,
    secret: 'book-model-fixture-only',
  );
  await _tap(tester, find.byTooltip('本书模型用途'));
  final rewrite = find.widgetWithText(ListTile, ModelScene.rewrite.label);
  await _until(tester, () => rewrite.evaluate().length == 1);
  await tester.ensureVisible(rewrite);
  expect(
    tester.widget<ListTile>(rewrite).subtitle,
    isA<Text>().having(
      (text) => text.data,
      'model',
      contains(_workbenchDefaultModel),
    ),
  );
  await _tap(tester, rewrite);
  await _tap(tester, find.widgetWithText(ListTile, _workbenchBookModelLabel));
  final effort = find.byTooltip('${ModelScene.rewrite.label}的推理强度');
  await _until(tester, () => effort.evaluate().length == 1);
  await tester.ensureVisible(effort);
  await _tap(tester, effort);
  await _tap(tester, find.text(ModelReasoningEffort.high.label));
  await _until(tester, () {
    final tiles = tester.widgetList<ListTile>(rewrite);
    final subtitle = tiles.singleOrNull?.subtitle;
    return subtitle is Text && subtitle.data!.contains('推理强度 高');
  });

  final defaults = ModelSceneBindings(services.modelServices);
  final defaultRewrite = await defaults.resolve(ModelScene.rewrite, () {});
  expect(defaultRewrite.service?.model, _workbenchDefaultModel);
  expect(defaultRewrite.choice.reasoning, ModelReasoningEffort.low);
  final scoped = defaults.forBook(services.books.store, book);
  final question = await scoped.resolve(ModelScene.question, () {});
  expect(question.inherited, isTrue);
  expect(question.service?.model, _workbenchDefaultModel);
  await _leaveWorkbenchSettings(tester, '本书模型用途');
  await _until(
    tester,
    () => find.text('AI 工作台').hitTestable().evaluate().isNotEmpty,
  );
  debugPrintSynchronously(
    'ZP_AI_BOOK_MODEL_OVERRIDE_VERIFIED defaultUnchanged=true',
  );
}

Future<void> _leaveWorkbenchSettings(WidgetTester tester, String title) async {
  final bar = find.widgetWithText(AppBar, title);
  await _until(tester, () => find.byType(BackButton).evaluate().length == 1);
  await _tap(
    tester,
    find.descendant(of: bar, matching: find.byType(BackButton)),
  );
}

Future<ModelService> _saveWorkbenchLiveService(AppServices services) async {
  final key = Platform.environment['ZERO_PLAYER_EPHEMERAL_TEXT_MODEL_KEY'];
  if (key == null || key.isEmpty) {
    throw StateError('The authorised temporary model credential is missing');
  }
  await services.modelServices.save(
    label: '阶段文本真服务',
    protocol: ModelServiceProtocol.openAiCompatible,
    endpoint: Uri.https('yibei-apc.com', '/v1'),
    model: 'deepseek-v4.1-flash',
    secret: key,
  );
  return (await services.modelServices.list()).single;
}

Future<void> _setWorkbenchDirection(
  WidgetTester tester,
  String direction, {
  required bool continueToNext,
  String? template,
  bool reviewAdopted = false,
  Future<void> Function()? beforeGenerate,
}) async {
  final field = find.widgetWithText(TextField, '直接描述你想怎么改');
  await _until(tester, () => field.hitTestable().evaluate().length == 1);
  await tester.enterText(field, direction);
  if (beforeGenerate != null) {
    await _checkWorkbenchWorkflowSwitch(tester, field, direction);
  }
  if (template != null) await _chooseWorkbenchPrompt(tester, template);
  if (reviewAdopted) await _verifyWorkbenchAdoptedChapterSelection(tester);
  if (continueToNext) {
    await tester.ensureVisible(find.text('采用后在同一分支继续下一章'));
    await _tap(tester, find.text('采用后在同一分支继续下一章'));
  }
  if (beforeGenerate != null) {
    await beforeGenerate();
    await _tap(tester, find.text('提示词'));
    await _tap(tester, find.text('改写提示词和历史版本'));
    await _leaveWorkbenchSettings(tester, '本书提示词');
    await _tap(tester, find.text('改写'));
    await _until(tester, () => field.evaluate().length == 1);
    expect(tester.widget<TextField>(field).controller!.text, direction);
    final next = find.widgetWithText(SwitchListTile, '采用后在同一分支继续下一章');
    await _revealStageControl(tester, next);
    expect(tester.widget<SwitchListTile>(next).value, continueToNext);
    debugPrintSynchronously(
      'ZP_AI_WORKBENCH_RETURN_VERIFIED draft=true continuation=true',
    );
  }
  final generate = find.widgetWithText(FilledButton, '生成改写');
  await tester.ensureVisible(generate);
  await _tap(tester, generate);
}

Future<void> _checkWorkbenchWorkflowSwitch(
  WidgetTester tester,
  Finder field,
  String direction,
) async {
  Future<void> switchTo(String from, String to) async {
    final current = find.text(from);
    await _tap(tester, await _revealStageControl(tester, current));
    final option = find.text(to).hitTestable();
    await _until(tester, () => option.evaluate().length == 1);
    await _tap(tester, option);
    await _until(tester, () => field.hitTestable().evaluate().length == 1);
  }

  await switchTo('自定义', '语言润色');
  await tester.enterText(field, _unusedPolishDraft);
  await switchTo('语言润色', '自定义');
  expect(tester.widget<TextField>(field).controller!.text, direction);
  Finder scopeIn(Finder anchor, String label) => find.descendant(
    of: find.ancestor(of: anchor, matching: find.byType(ListView)),
    matching: find.widgetWithText(ChoiceChip, label),
  );
  final whole = scopeIn(field, '本章正文');
  await _tap(tester, await _revealStageControl(tester, whole));
  await _tap(tester, find.text('问答'));
  final here = scopeIn(find.text('打开问答'), '当前位置');
  await _tap(tester, here);
  await _until(tester, () => tester.widget<ChoiceChip>(here).selected);
  await _tap(tester, find.text('改写'));
  await _revealStageControl(tester, whole);
  await _until(tester, () => whole.hitTestable().evaluate().length == 1);
  expect(tester.widget<ChoiceChip>(whole).selected, isTrue);
}

Future<void> _verifyWorkbenchAdoptedChapterSelection(
  WidgetTester tester,
) async {
  final field = find.widgetWithText(ListTile, '选择已采用的前文改写');
  final first = find.widgetWithText(CheckboxListTile, '带入第 1 章的改写');
  await _tap(tester, await _revealStageControl(tester, field));
  await _until(tester, () => first.hitTestable().evaluate().length == 1);
  expect(tester.widget<CheckboxListTile>(first).value, isTrue);
  await _tap(tester, first);
  expect(tester.widget<CheckboxListTile>(first).value, isFalse);
  await _tapActiveTrial(tester, '取消');
  await _tap(tester, await _revealStageControl(tester, field));
  await _until(tester, () => first.hitTestable().evaluate().length == 1);
  expect(tester.widget<CheckboxListTile>(first).value, isTrue);
  await _tap(tester, find.byTooltip('查看第 1 章的变更'));
  await _until(
    tester,
    () => find
        .byWidgetPredicate(
          (widget) =>
              widget is SelectableText && widget.data == _firstWorkbenchDraft,
        )
        .evaluate()
        .isNotEmpty,
  );
  await _tapActiveTrial(tester, '确认前文变更');
}

Future<void> _chooseWorkbenchPrompt(WidgetTester tester, String name) async {
  final advanced = find.widgetWithText(ExpansionTile, '进阶提示词');
  await _tap(tester, await _revealStageControl(tester, advanced));
  final field = find.widgetWithText(DropdownButtonFormField<String>, '本次改写模板');
  await _tap(tester, await _revealStageControl(tester, field));
  final entry = find.textContaining(name).hitTestable();
  await _until(tester, () => entry.evaluate().length == 1);
  await _tap(tester, entry);
}

Future<String> _runWorkbenchRequest(
  WidgetTester tester, {
  required bool live,
  bool first = false,
}) async {
  await _until(
    tester,
    () =>
        find.text('准备模型请求').hitTestable().evaluate().isNotEmpty ||
        find.text('同意此用途').hitTestable().evaluate().isNotEmpty,
    failure: () => 'Missing rewrite preflight. ${_trialDialogState(tester)}',
  );
  if (find.text('同意此用途').hitTestable().evaluate().isNotEmpty) {
    expect(first, isTrue);
    await _tapActiveTrial(tester, '同意此用途');
  }
  await _tapActiveTrial(tester, '准备模型请求');
  await _tapActiveTrial(tester, '预览请求');
  final wire = live
      ? await _visibleConfiguredTrialJson(
          tester,
          endpoint: 'https://yibei-apc.com/v1/chat/completions',
        )
      : await _visibleConfiguredTrialJson(tester);
  final request = jsonDecode(wire) as Map;
  expect(request['reasoning_effort'], live ? 'low' : 'high');
  if (!live) expect(request['model'], _workbenchBookModel);
  await _tapActiveTrial(tester, '确认执行一次');
  await _tapActiveTrial(tester, '带回草稿编辑');
  final editor = find.widgetWithText(TextField, '本机试写');
  await _until(tester, () => editor.hitTestable().evaluate().length == 1);
  expect(tester.widget<TextField>(editor).controller!.text, contains('铜铃'));
  return wire;
}

Future<void> _adoptWorkbenchDraft(
  WidgetTester tester, {
  bool create = false,
}) async {
  await _tapActiveTrial(tester, '采用到分支');
  if (create) {
    await _tapActiveTrial(tester, '创建全书分支');
    final name = find.descendant(
      of: find.widgetWithText(AlertDialog, '命名全书分支'),
      matching: find.byType(TextField),
    );
    await _until(tester, () => name.hitTestable().evaluate().length == 1);
    await tester.enterText(name, _workbenchBranch);
    await _tapActiveTrial(tester, '创建');
  } else {
    await _tapActiveTrial(tester, '采用到当前分支');
  }
}

Future<void> _verifyWorkbenchQuestion(
  WidgetTester tester, {
  bool live = false,
  AppServices? services,
}) async {
  if (!live) await _tap(tester, find.byTooltip('AI 工作台'));
  await _tap(tester, find.text('问答'));
  await _tapActiveTrial(tester, '打开问答');
  await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
  final input = find.widgetWithText(TextField, '关于当前正文的问题');
  await _until(tester, () => input.hitTestable().evaluate().length == 1);
  expect(find.text('章节问答'), findsOneWidget);
  await tester.enterText(input, _workbenchQuestion);
  await _tapActiveTrial(tester, '预览请求');
  await _tapActiveTrial(tester, '确认执行一次');
  final citation = find.text('查看原文出处');
  await _until(tester, () => citation.evaluate().isNotEmpty);
  if (live) {
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            widget.data?.contains('铜铃') == true &&
            !widget.data!.startsWith('{'),
      ),
      findsWidgets,
    );
    await _tap(tester, await _revealStageControl(tester, citation.first));
  } else {
    expect(find.text('守门人听到的是铜铃。'), findsOneWidget);
    await _verifyReferencedFollowUp(tester, input, services!);
  }
  await _until(
    tester,
    () =>
        find.text('章节问答').evaluate().isEmpty &&
        (_viewport(tester)?.text.contains(_secondWorkbenchDraft) ?? false),
  );
  debugPrintSynchronously('ZP_AI_WORKBENCH_QUESTION_CITATION_VERIFIED');
}

String _firstWorkbenchAnswer() => citedQuestionFixture(
  [
    {
      'kind': 'source',
      'text': '守门人听到的是铜铃。',
      'quote': _workbenchRepeatedQuote,
      'occurrence': 1,
    },
    {'kind': 'inference', 'text': '铃声可能提示守门人行动。'},
    {'kind': 'insufficient', 'text': '原文没有说明是谁碰了铃。'},
  ],
  followUps: [_workbenchFollowUp],
);

String _secondWorkbenchAnswer() => citedQuestionFixture([
  {
    'kind': 'source',
    'text': '推门之后，第二次响起铜铃。',
    'quote': _workbenchRepeatedQuote,
    'occurrence': 2,
  },
]);

Map _workbenchQuestionMaterial(String wire) =>
    jsonDecode(
          _guideMessage(
            wire,
          ).split('\n').singleWhere((line) => line.startsWith('{"question":')),
        )
        as Map;

Future<void> _verifyReferencedFollowUp(
  WidgetTester tester,
  Finder input,
  AppServices services,
) async {
  expect(find.text('模型推断'), findsOneWidget);
  expect(find.text('证据不足'), findsOneWidget);
  await _until(tester, () => tester.widget<TextField>(input).enabled == true);
  await _stageField(tester, '关于当前正文的问题', _workbenchFollowUp);
  expect(tester.widget<TextField>(input).controller!.text, _workbenchFollowUp);
  final plain = await _previewWorkbenchQuestionMaterial(tester);
  expect(plain['question'], _workbenchFollowUp);
  expect(plain.containsKey('history'), isFalse);
  final suggestion = find.widgetWithText(ActionChip, _workbenchFollowUp);
  await _tap(tester, await _revealStageControl(tester, suggestion));
  final follow = await _previewWorkbenchQuestionMaterial(tester);
  expect(follow['question'], _workbenchFollowUp);
  final previous = (follow['history'] as List).single as Map;
  expect(previous['question'], _workbenchQuestion);
  expect((previous['claims'] as List).first['text'], '守门人听到的是铜铃。');
  await _tapActiveTrial(tester, '确认执行一次');
  final answer = find.text('推门之后，第二次响起铜铃。');
  await _until(tester, () => answer.evaluate().isNotEmpty);
  final citation = find.text('查看原文出处').last;
  await _tap(tester, await _revealStageControl(tester, citation));
  await _until(tester, () {
    final reader = _viewport(tester);
    final start = reader?.text.lastIndexOf(_workbenchRepeatedQuote) ?? -1;
    return start >= 0 &&
        reader!.highlight ==
            TextRange(
              start: start,
              end: start + _workbenchRepeatedQuote.length,
            );
  });
  await _tapActiveTrial(tester, '返回问答');
  await _until(tester, () => answer.evaluate().isNotEmpty);
  expect(find.text(_workbenchQuestion), findsOneWidget);
  final policy = services.externalSharingPolicy;
  final target = policy.consents.singleWhere(
    (item) => item.purpose == ExternalSharingPurpose.questionAnswering,
  );
  await policy.setConsent(target, false);
  await _until(tester, () => find.text('章节问答').evaluate().isEmpty);
  expect(answer, findsNothing);
  debugPrintSynchronously(
    'ZP_AI_QUESTION_THREAD_VERIFIED answers=2 historyOptIn=true occurrence=2 revoked=true',
  );
}

Future<Map> _previewWorkbenchQuestionMaterial(WidgetTester tester) async {
  await _tapActiveTrial(tester, '预览请求');
  await _until(
    tester,
    () => find.text('确认执行一次').hitTestable().evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
  return _workbenchQuestionMaterial(await _visibleConfiguredTrialJson(tester));
}

Future<void> verifyAiWorkbenchLiveQuestion(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-real-ai-question-');
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    enableModelTransport: true,
  );
  final counters = PerformanceCounters.enabled;
  try {
    await _prepareTrialShelf(services);
    final (book, _) = await _seedBook(
      services,
      firstBody: _secondWorkbenchDraft,
      secondBody: _firstWorkbenchBody,
      withWork: false,
    );
    final service = await _saveWorkbenchLiveService(services);
    final bindings = ModelSceneBindings(services.modelServices);
    await bindings.assign(
      scene: ModelScene.question,
      previous: await bindings.load(() {}),
      mode: ModelBindingMode.service,
      service: service,
      check: () {},
    );
    PerformanceCounters.enabled = true;
    int requests() => PerformanceCounters.snapshot()['network.started'] ?? 0;
    final began = requests();
    await _pumpAiWorkbenchShelf(tester, services);
    await _tap(tester, find.text(book.title));
    await _tap(tester, find.widgetWithText(OutlinedButton, 'AI 工作台'));
    await _verifyWorkbenchQuestion(tester, live: true);
    expect(requests() - began, 1);
    debugPrintSynchronously(
      'ZP_AI_WORKBENCH_LIVE_QUESTION_VERIFIED calls=1 citation=true',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    PerformanceCounters.enabled = counters;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _verifyWorkbenchBranches(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('AI 工作台'));
  await _tap(tester, find.text('分支'));
  await _tap(tester, find.text('管理与切换分支'));
  await _until(
    tester,
    () => find.text(_workbenchBranch).hitTestable().evaluate().isNotEmpty,
  );
  debugPrintSynchronously('ZP_AI_WORKBENCH_BRANCH_MANAGER_VERIFIED');
}

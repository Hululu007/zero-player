part of 'phase_two_work_edition_test.dart';

const _guideFirst = '请守门人核对旗号。';
const _guideSecond = '让信使点灯后再停船。';
const _guideThird = '由同伴转告停船命令。';
const _firstGuideTitle = '请求核对';
const _chosenGuideTitle = '灯光示意';
const _guidedLocalDraft = '信使低声请求核对。';
const _guidedModelDraft = '信使追加了一次灯号😊';

final _guideResponse = jsonEncode([
  {
    'title': _firstGuideTitle,
    'impact': '守门人先确认收到红旗。',
    'direction': _guideFirst,
  },
  {
    'title': _chosenGuideTitle,
    'impact': '信使发出补充信号。',
    'direction': _guideSecond,
  },
  {'title': '同伴传令', 'impact': '同伴接过传令的工作。', 'direction': _guideThird},
]);

Future<void> _guidedWorkTrial(WidgetTester tester) async {
  final local = <BookAssistantPrompt>[];
  final configured = <String>[];
  final assistant = BookReadingAssistant(
    FakeBookAssistantProvider((prompt, token) async {
      token.check();
      local.add(prompt);
      return prompt.purpose == BookAssistantPurpose.creativeDirections
          ? _guideResponse
          : _guidedLocalDraft;
    }),
    purposes: const {
      BookAssistantPurpose.creative,
      BookAssistantPurpose.creativeDirections,
    },
  );
  final root = await Directory.systemTemp.createTemp('zero-work-guidance-');
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    bookReadingAssistant: assistant,
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        configured.add(request.jsonBody);
        return chatCompletionFixture(
          _guideMessage(
                request.jsonBody,
              ).contains(BookWorkTrialDirection.outputContract)
              ? _guideResponse
              : _guidedModelDraft,
        );
      },
    ),
  );
  final counters = PerformanceCounters.enabled;
  const platform = MethodChannel('zero_player/platform');
  final useInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
  try {
    if (Platform.isAndroid) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(platform, (
        call,
      ) async {
        if (call.method == 'isMetered') return false;
        throw MissingPluginException();
      });
    }
    if (useInput) tester.testTextInput.register();
    await _prepareTrialShelf(services);
    const original = '引导验收前段。\n\n$_trialParagraph';
    final (book, chapters) = await _seedBook(
      services,
      secondBody: original,
      thirdBody: '未来章节正文。',
    );
    final revision = await _addTrialFacts(services, book, chapters);
    final target = await _bindTrialService(services);
    PerformanceCounters.enabled = true;
    final network = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _openLiveWorkTrial(tester, services, book, revision.count);
    if (Platform.isAndroid) _resumeTrialFixture(tester);
    await _openTrialScope(tester);
    await _verifyLocalGuidance(tester, services, book, local);
    expect((await assistant.usage(services.books.store)).requests, 2);
    await _verifyConfiguredGuidance(
      tester,
      services.externalSharingPolicy,
      target,
      configured,
    );
    await _verifyGuidedAdoption(
      tester,
      services,
      book,
      chapters[1],
      revision,
      original,
    );
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, network);
    expect(tester.takeException(), isNull);
    debugPrintSynchronously('ZP_WORK_GUIDED_TRIAL_VERIFIED');
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    if (useInput) tester.testTextInput.unregister();
    if (Platform.isAndroid) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        platform,
        null,
      );
    }
    PerformanceCounters.enabled = counters;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _verifyLocalGuidance(
  WidgetTester tester,
  AppServices services,
  Book book,
  List<BookAssistantPrompt> calls,
) async {
  final material = await _visibleTrialJson(tester);
  expect(calls, isEmpty);
  await _chooseGuidanceChannel(tester, '本机助手');
  final candidate = find.widgetWithText(ListTile, _firstGuideTitle);
  await _tap(tester, candidate);
  expect(calls, hasLength(1));
  await _tapActiveTrial(tester, '关闭');
  expect(
    await services.books.store.readBookValue(
      book,
      BookCreativeDrafts.storageKey(book),
    ),
    isNull,
  );
  await _tapActiveTrial(tester, '核对试写材料');
  await _chooseGuidanceChannel(tester, '本机助手');
  await _tap(tester, candidate);
  expect(calls, hasLength(1));
  final suggestions = calls.single;
  expect(suggestions.purpose, BookAssistantPurpose.creativeDirections);
  expect(suggestions.quote, _trialQuote);
  expect(
    suggestions.renderedPrompt,
    contains(BookWorkTrialDirection.outputContract),
  );
  expect(suggestions.renderedPrompt, endsWith(material));
  _expectNoHiddenTrialFacts(suggestions.renderedPrompt!);
  await _tapActiveTrial(tester, '生成本机试写');
  await _until(
    tester,
    () => find.text(_guidedLocalDraft).evaluate().isNotEmpty,
  );
  expect(calls, hasLength(2));
  expect(calls.last.purpose, BookAssistantPurpose.creative);
  expect(calls.last.input, _guideFirst);
  expect(calls.last.renderedPrompt, endsWith(material));
  expect(calls.last.renderedPrompt, isNot(contains(_guideSecond)));
  expect(calls.last.renderedPrompt, isNot(contains(_guideThird)));
  expect(calls.last.id, isNot(suggestions.id));
}

Future<void> _verifyConfiguredGuidance(
  WidgetTester tester,
  ExternalSharingPolicy policy,
  ExternalSharingTarget target,
  List<String> calls,
) async {
  await _previewGuidance(tester);
  final suggestions = await _visibleConfiguredTrialJson(tester);
  final prompt = _guideMessage(suggestions);
  _expectTrialContext(prompt.substring(prompt.lastIndexOf('\n') + 1), first: 2);
  expect(prompt, contains(_trialQuote));
  expect(prompt, contains(BookWorkTrialDirection.outputContract));
  expect(calls, isEmpty);
  await _tapActiveTrial(tester, '确认执行一次');
  final body = await _verifyGuidedBodyPreview(tester);
  expect(calls, [suggestions]);
  final direction = _guideMessage(body);
  expect(direction, contains(_guideSecond));
  expect(direction, isNot(contains(_guideFirst)));
  expect(direction, isNot(contains(_guideThird)));
  expect(direction, isNot(contains(BookWorkTrialDirection.outputContract)));
  _expectTrialContext(
    direction.substring(direction.lastIndexOf('\n') + 1),
    first: 2,
  );
  expect(find.textContaining('今日用量 1/'), findsOneWidget);
  await policy.setConsent(target, false);
  await _until(tester, () => find.text('模型试写选区').evaluate().isEmpty);
  expect(calls, [suggestions]);
  expect(find.text(_guidedLocalDraft), findsOneWidget);
  debugPrintSynchronously('ZP_WORK_GUIDED_REVOKED_BEFORE_DRAFT');

  await _previewGuidance(tester);
  await _tapActiveTrial(tester, '读取已保存结果');
  final reopenedBody = await _verifyGuidedBodyPreview(tester);
  expect(reopenedBody, body);
  expect(calls, [suggestions]);
  await _tapActiveTrial(tester, '确认执行一次');
  await _until(
    tester,
    () => find.text(_guidedModelDraft).evaluate().isNotEmpty,
  );
  expect(calls, [suggestions, body]);
  await _tapActiveTrial(tester, '带回草稿编辑');
  await _until(
    tester,
    () =>
        find.text(_guidedModelDraft).evaluate().isNotEmpty &&
        find.text('模型试写选区').evaluate().isEmpty,
  );
}

Future<void> _previewGuidance(WidgetTester tester) async {
  await _tapActiveTrial(tester, '核对试写材料');
  await _chooseGuidanceChannel(tester, '模型服务');
  await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
  await _until(
    tester,
    () => find.text('模型试写方向').hitTestable().evaluate().length == 1,
  );
  await _tapActiveTrial(tester, '预览请求');
  await _until(tester, () => find.text('查看完整请求内容').evaluate().length == 1);
}

Future<void> _chooseGuidanceChannel(WidgetTester tester, String label) async {
  final menu = find.byWidgetPredicate(
    (widget) =>
        widget is PopupMenuButton<BookWorkTrialChannel> && widget.enabled,
  );
  Future<void> tapAfterTransition(Finder finder) async {
    await _until(tester, () {
      final element = finder.hitTestable().evaluate().singleOrNull;
      final route = element == null ? null : ModalRoute.of(element);
      return route?.isCurrent == true && route?.animation?.isCompleted == true;
    }, failure: () => '未完成引导选项转场 $finder。${_trialDialogState(tester)}');
    await _tap(tester, finder);
  }

  await tapAfterTransition(menu);
  await tapAfterTransition(
    find.widgetWithText(PopupMenuItem<BookWorkTrialChannel>, label),
  );
}

Future<String> _verifyGuidedBodyPreview(WidgetTester tester) async {
  final option = find.widgetWithText(ListTile, _chosenGuideTitle);
  await _until(tester, () => option.evaluate().length == 1);
  await tester.ensureVisible(option);
  await _tap(tester, option);
  await _until(
    tester,
    () => find.text('模型试写选区').hitTestable().evaluate().length == 1,
  );
  await _tapActiveTrial(tester, '预览请求');
  await _until(tester, () => find.text('查看完整请求内容').evaluate().length == 1);
  return _visibleConfiguredTrialJson(tester);
}

String _guideMessage(String body) {
  final protocol = jsonDecode(body) as Map<String, dynamic>;
  return (protocol['messages'] as List).last['content'] as String;
}

Future<void> _verifyGuidedAdoption(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookChapter chapter,
  BookWorkBranch revision,
  String original,
) async {
  final variants = BookChapterVariants(services.books, book, chapter);
  final token = CancellationToken();
  expect(await variants.workBranches(token), [revision]);
  await _tapActiveTrial(tester, '采用到分支');
  await _tapActiveTrial(tester, '采用到当前分支');
  await _until(
    tester,
    () =>
        _viewport(
          tester,
        )?.text.contains(_adoptionParagraph(_guidedModelDraft)) ??
        false,
  );
  final after = (await variants.workBranches(token)).single;
  expect(after.count, revision.count + 1);
  expect((await variants.workHistory(after.id, token))[1].id, revision.head);
  final snapshot = await BookReadingSnapshotReader(
    services.books,
  ).readLocal(book, chapter, token);
  expect(snapshot.body, original);
}

part of 'phase_two_work_edition_test.dart';

const _trialDirection = '改成短句，沿用信使的视角。';
const _trialQuote = '重复😊';
const _trialParagraph = '船尾$_trialQuote，转头又见$_trialQuote。';
const _trialLocalResult = '船尾有两次回响。';
const _trialConfiguredResult = '信使回头。船尾又响了一声。';
const _trialCurrent = '红旗表示停船。';
const _trialBefore = '两次闪光表示集合。';
const _trialPending = '待核对的暗号正文';
const _trialLaterInCurrent = '提前写下的未来结局';
const _trialFuture = '只在第三章出现的秘密';
final _trialEndpoint = Uri.parse('https://work-trial.example.test/v1');

Future<void> _reviewWorkTrial(WidgetTester tester) async {
  final local = <BookAssistantPrompt>[];
  final configured = <String>[];
  final root = await Directory.systemTemp.createTemp('zero-work-trial-');
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    bookReadingAssistant: BookReadingAssistant(
      FakeBookAssistantProvider((prompt, token) async {
        token.check();
        local.add(prompt);
        return _trialLocalResult;
      }),
    ),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        configured.add(request.jsonBody);
        return chatCompletionFixture(_trialConfiguredResult);
      },
    ),
  );
  final counters = PerformanceCounters.enabled;
  const platform = MethodChannel('zero_player/platform');
  final useTestInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
  try {
    // Keep the fixture's protocol submission inside this offline process.
    if (Platform.isAndroid) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(platform, (
        call,
      ) async {
        if (call.method == 'isMetered') return false;
        throw MissingPluginException();
      });
    }
    if (useTestInput) tester.testTextInput.register();
    await _prepareTrialShelf(services);
    final (book, chapters) = await _seedBook(
      services,
      secondBody: '预备场景。\n\n$_trialParagraph',
      thirdBody: '未来章节正文。',
    );
    final revision = await _addTrialFacts(services, book, chapters);
    final target = await _bindTrialService(services);
    PerformanceCounters.enabled = true;
    final network = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _openLiveWorkTrial(tester, services, book, revision.count);
    if (Platform.isAndroid) _resumeTrialFixture(tester);
    debugPrintSynchronously('ZP_WORK_TRIAL_LIVE_EDITION');
    await _reviewLocalTrial(tester, services, book, local);
    debugPrintSynchronously('ZP_WORK_TRIAL_LOCAL_PAYLOAD_VERIFIED');
    await _reviewConfiguredTrial(
      tester,
      services.externalSharingPolicy,
      target,
      configured,
    );
    final saved = await services.books.store.readBookValue(
      book,
      BookCreativeDrafts.storageKey(book),
    );
    expect(jsonEncode(saved), contains(_trialConfiguredResult));
    expect(jsonEncode(saved), contains(_trialLocalResult));
    expect(
      (await BookChapterVariants(
        services.books,
        book,
        chapters[1],
      ).workBranches(CancellationToken())).single,
      revision,
    );
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, network);
    expect(tester.takeException(), isNull);
    debugPrintSynchronously('ZP_WORK_TRIAL_CONFIGURED_PAYLOAD_VERIFIED');
  } finally {
    if (useTestInput) tester.testTextInput.unregister();
    if (Platform.isAndroid) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        platform,
        null,
      );
    }
    PerformanceCounters.enabled = counters;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

void _resumeTrialFixture(WidgetTester tester) {
  final lifecycle = tester.binding.lifecycleState;
  expect(
    lifecycle,
    anyOf(isNull, AppLifecycleState.inactive, AppLifecycleState.resumed),
  );
  if (lifecycle != AppLifecycleState.resumed) {
    // A running driver can retain inactive or reset lifecycle data between cases.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    debugPrintSynchronously('ZP_WORK_TRIAL_ANDROID_FIXTURE_RESUMED');
  }
}

Future<void> _prepareTrialShelf(AppServices services) async {
  await services.settings.load();
  await services.supervision.load();
  if (Platform.isAndroid) {
    // Keep native insets fixed during the driver’s precise pointer gestures.
    await services.books.store.write(
      readerPreferencesKey,
      const ReaderPreferences(immersive: false).toJson(),
    );
  }
  // An unrelated live catalog migration correctly expires reader leases.
  final catalog = await AoaoStarBookCatalog.load();
  final filter = services.contentPolicy.filterAdult ? 'filtered' : 'all';
  await services.books.store.write(
    'books_catalog_revision',
    '${catalog.revision}:adult-$filter:2',
  );
}

Future<void> _reviewLocalTrial(
  WidgetTester tester,
  AppServices services,
  Book book,
  List<BookAssistantPrompt> calls,
) async {
  await _openTrialScope(tester);
  _expectTrialContext(await _visibleTrialJson(tester), first: 2);
  expect(calls, isEmpty);
  await _tap(tester, find.widgetWithText(TextButton, '关闭'));
  await tester.pumpAndSettle();
  expect(
    await services.books.store.readBookValue(
      book,
      BookCreativeDrafts.storageKey(book),
    ),
    isNull,
  );
  await _tap(tester, find.widgetWithText(TextButton, '核对试写材料'));
  final start = find.widgetWithText(TextField, '设定起始章');
  await _changeTxtField(tester, '设定起始章', '3');
  expect(find.text('请输入当前章或更早的章节号'), findsOneWidget);
  expect(
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '预览此范围'))
        .onPressed,
    isNull,
  );
  await tester.ensureVisible(start);
  await _changeTxtField(tester, '设定起始章', '1');
  await _tapActiveTrial(tester, '预览此范围');
  final wider = await _visibleTrialJson(tester);
  _expectTrialContext(wider, first: 1);
  await _changeTxtField(tester, '试写方向', _trialDirection);
  await _tapActiveTrial(tester, '开始本机试写');
  await _until(
    tester,
    () => find.text('试写已生成，可编辑后保存或采用').evaluate().isNotEmpty,
  );
  expect(calls, hasLength(1));
  expect(calls.single.quote, _trialQuote);
  expect(calls.single.input, _trialDirection);
  final input = calls.single.renderedPrompt!;
  expect(
    utf8.encode(input.substring(input.lastIndexOf('\n') + 1)),
    utf8.encode(wider),
  );
  _expectNoHiddenTrialFacts(input);
  await _tapActiveTrial(tester, '保存草稿');
  await _until(tester, () => find.text('草稿已保存').evaluate().isNotEmpty);
}

Future<void> _reviewConfiguredTrial(
  WidgetTester tester,
  ExternalSharingPolicy policy,
  ExternalSharingTarget target,
  List<String> calls,
) async {
  await _previewConfiguredTrial(tester, consent: true);
  expect(calls, isEmpty);
  await policy.setConsent(target, false);
  await _until(tester, () => find.text('模型试写选区').evaluate().isEmpty);
  await _until(
    tester,
    () =>
        find
            .widgetWithText(TextButton, '核对试写材料')
            .hitTestable()
            .evaluate()
            .length ==
        1,
  );
  expect(calls, isEmpty);
  expect(find.text('扇动蝴蝶的翅膀'), findsOneWidget);
  debugPrintSynchronously('ZP_WORK_TRIAL_REVOKED_WITH_ZERO_CALLS');
  await _previewConfiguredTrial(tester, consent: true);
  final fullRequest = await _visibleConfiguredTrialJson(tester);
  await _tapActiveTrial(tester, '确认执行一次');
  await _until(
    tester,
    () => find.text(_trialConfiguredResult).evaluate().isNotEmpty,
  );
  expect(calls, hasLength(1));
  expect(utf8.encode(calls.single), utf8.encode(fullRequest));
  final protocol = jsonDecode(fullRequest) as Map<String, dynamic>;
  final message = (protocol['messages'] as List).last['content'] as String;
  _expectTrialContext(
    message.substring(message.lastIndexOf('\n') + 1),
    first: 2,
  );
  _expectNoHiddenTrialFacts(message);
  expect(message, contains(_trialQuote));
  expect(message, contains(_trialDirection));
  await _tapActiveTrial(tester, '带回草稿编辑');
  await _until(
    tester,
    () =>
        find.text(_trialConfiguredResult).evaluate().isNotEmpty &&
        find.text('模型试写选区').evaluate().isEmpty,
  );
  await _tapActiveTrial(tester, '保存草稿');
  await _until(tester, () => find.text('草稿已保存').evaluate().isNotEmpty);
}

Future<BookWorkBranch> _addTrialFacts(
  AppServices services,
  Book book,
  List<BookChapter> chapters,
) async {
  final token = CancellationToken();
  final current = BookChapterVariants(services.books, book, chapters[1]);
  var branch = (await current.workBranches(token)).single;
  final last = BookChapterVariants(services.books, book, chapters[2]);
  final futureEdit = await _adopt(last, '未来分支正文。', token);
  branch = await last.addChapterToWorkBranch(
    chapterBranchId: futureEdit.id,
    chapterRevision: futureEdit.revisions.single,
    token: token,
    existing: branch,
  );
  for (final (index, note) in [
    (
      1,
      const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '信号旗',
        entity: '东码头旗',
        perspective: '信使',
        property: '指令',
        content: _trialCurrent,
        checked: true,
      ),
    ),
    (
      1,
      const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '悬案',
        property: '暗号',
        content: _trialPending,
      ),
    ),
    (
      1,
      const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '后续线索',
        property: '结局',
        content: _trialLaterInCurrent,
        activeChapters: (first: 3, last: null),
        checked: true,
      ),
    ),
    (
      2,
      const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '未来信件',
        property: '秘密',
        content: _trialFuture,
        checked: true,
      ),
    ),
  ]) {
    branch = await current.saveWorkStoryEntry(
      expected: branch,
      chapterId: chapters[index].id,
      entry: note,
      entryDigest: null,
      token: token,
    );
  }
  return branch;
}

Future<ExternalSharingTarget> _bindTrialService(AppServices services) async {
  await services.modelServices.save(
    label: '合成试写测试',
    protocol: ModelServiceProtocol.openAiCompatible,
    endpoint: _trialEndpoint,
    model: 'trial-fixture',
    secret: 'isolated-fixture-key',
  );
  final service = (await services.modelServices.list()).single;
  final bindings = ModelSceneBindings(services.modelServices);
  await bindings.assign(
    scene: ModelScene.rewrite,
    mode: ModelBindingMode.service,
    previous: await bindings.load(() {}),
    service: service,
    check: () {},
  );
  return ExternalSharingTarget(
    endpoint: _trialEndpoint,
    serviceId: service.id,
    purpose: ExternalSharingPurpose.rewrite,
  );
}

Future<void> _openLiveWorkTrial(
  WidgetTester tester,
  AppServices services,
  Book book,
  int revision,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: BooksPage(services: services, kind: BookKind.text, initialTab: 1),
      ),
    ),
  );
  await _tap(tester, find.text(book.title));
  await _tapActiveTrial(tester, '开始阅读');
  await _tap(tester, find.byTooltip('阅读菜单'));
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text('本章版本'));
  await _tap(tester, find.text('全书分支'));
  await _tap(tester, find.widgetWithText(ListTile, '离线分支'));
  await _tap(tester, find.widgetWithText(ListTile, '版本 $revision'));
  await _tapActiveTrial(tester, '阅读此版本');
  await _until(
    tester,
    () => _viewport(tester)?.text.contains(_replacement) ?? false,
  );
  await _tap(tester, find.byTooltip('阅读菜单'));
  await _tap(tester, find.byTooltip('下一章'));
  await _until(
    tester,
    () => _viewport(tester)?.text.contains(_trialParagraph) ?? false,
  );
}

Future<void> _openTrialScope(WidgetTester tester) async {
  await _selectLastQuote(
    tester,
    find.textContaining(_trialParagraph, findRichText: true),
    _trialQuote,
    '创意改写',
  );
  await _tap(tester, find.widgetWithText(TextButton, '核对试写材料'));
}

Future<String> _visibleTrialJson(WidgetTester tester) async {
  final panel = find.text('查看实际设定材料');
  await _until(
    tester,
    () => panel.evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
  await tester.ensureVisible(panel);
  await _tap(tester, panel);
  final material = find.byWidgetPredicate(
    (widget) =>
        widget is SelectableText &&
        (widget.data?.startsWith('{"startChapter":') ?? false),
  );
  await _until(
    tester,
    () => material.evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
  return tester.widget<SelectableText>(material).data!;
}

Future<void> _previewConfiguredTrial(
  WidgetTester tester, {
  required bool consent,
}) async {
  await _tap(tester, find.widgetWithText(TextButton, '核对试写材料'));
  await _until(
    tester,
    () => find.text('查看实际设定材料').evaluate().length == 1,
    failure: () => _visibleTxtLabels(tester),
  );
  await _changeTxtField(tester, '试写方向', _trialDirection);
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump(const Duration(milliseconds: 100));
  await _tapActiveTrial(tester, '检查试写服务');
  await _until(
    tester,
    () => find.text('模型授权检查').hitTestable().evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
  if (consent) await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
  await _tapActiveTrial(tester, '预览请求');
  await _until(
    tester,
    () => find.text('确认执行一次').hitTestable().evaluate().length == 1,
  );
}

Future<String> _visibleConfiguredTrialJson(
  WidgetTester tester, {
  String endpoint = 'https://work-trial.example.test/v1/chat/completions',
}) async {
  await _until(
    tester,
    () => find.text(endpoint).evaluate().length == 1,
    failure: () => '没有显示完整请求地址 $endpoint。${_trialDialogState(tester)}',
  );
  final panel = find.text('查看完整请求内容');
  await tester.ensureVisible(panel);
  await _tap(tester, panel);
  final payload = find.byWidgetPredicate(
    (widget) =>
        widget is SelectableText &&
        (widget.data?.startsWith('{"model":') ?? false),
  );
  await _until(tester, () => payload.evaluate().length == 1);
  return tester.widget<SelectableText>(payload).data!;
}

Future<void> _tapActiveTrial(WidgetTester tester, String label) async {
  final enabled = find.byWidgetPredicate(
    (widget) => widget is ButtonStyleButton && widget.onPressed != null,
  );
  final button = find.ancestor(of: find.text(label), matching: enabled);
  await _until(
    tester,
    () => button.hitTestable().evaluate().length == 1,
    failure: () => '缺少可用操作 $label。 ${_trialDialogState(tester)}',
  );
  await tester.tap(button.hitTestable());
  await tester.pump();
}

String _trialDialogState(WidgetTester tester) {
  final dialogs = tester.widgetList<AlertDialog>(
    find.byType(AlertDialog, skipOffstage: false),
  );
  final titles = dialogs.map(
    (dialog) => dialog.title is Text ? (dialog.title as Text).data : null,
  );
  return 'lifecycle=${WidgetsBinding.instance.lifecycleState} '
      'dialogs=${titles.join("|")} ${_visibleTxtLabels(tester)}';
}

void _expectTrialContext(String input, {required int first}) {
  final expected = jsonEncode({
    'startChapter': first,
    'throughChapter': 2,
    'chaptersWithoutNotes': 0,
    'facts': [
      if (first == 1)
        {
          'chapter': '第 1 章',
          'subject': '灯号',
          'property': '规则',
          'content': _trialBefore,
          'locked': false,
        },
      {
        'chapter': '第 2 章',
        'subject': '信号旗',
        'entity': '东码头旗',
        'property': '指令',
        'perspective': '信使',
        'content': _trialCurrent,
        'locked': false,
      },
    ],
  });
  expect(utf8.encode(input), utf8.encode(expected));
  _expectNoHiddenTrialFacts(input);
}

void _expectNoHiddenTrialFacts(String input) {
  for (final withheld in [_trialPending, _trialLaterInCurrent, _trialFuture]) {
    expect(input, isNot(contains(withheld)));
  }
}

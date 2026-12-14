part of 'phase_two_work_edition_test.dart';

const _originalScene = '守门人坐在外面，等船靠岸。';
const _originalBody = '第 2 章\n\n$_originalScene\n\n$_trialParagraph';
const _originalWorkName = '从原作开始的分支';

Future<void> _originalWorkTrial(WidgetTester tester) async {
  final calls = <String>[];
  final root = await Directory.systemTemp.createTemp('zero-original-work-');
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        calls.add(request.jsonBody);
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
  final useInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
  const platform = MethodChannel('zero_player/platform');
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
    final (book, chapters) = await _seedBook(
      services,
      secondBody: _originalBody,
      withWork: false,
    );
    await _bindTrialService(services);
    final variants = BookChapterVariants(services.books, book, chapters[1]);
    PerformanceCounters.enabled = true;
    final network = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _openOriginalTrialReading(tester, services, book);
    if (Platform.isAndroid) _resumeTrialFixture(tester);
    await _verifyOriginalToolbarDraft(tester, variants);
    expect(calls, isEmpty);
    await _selectLastQuote(
      tester,
      find.textContaining(_trialParagraph, findRichText: true),
      _trialQuote,
      '创意改写',
    );
    expect(await variants.workBranches(CancellationToken()), isEmpty);
    await _generateOriginalDraft(tester, calls);
    await _acceptFirstWorkEdition(tester, variants);
    expect(calls, hasLength(2));
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, network);
    debugPrintSynchronously('ZP_ORIGINAL_WORK_TRIAL_VERIFIED');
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

Future<void> _openOriginalTrialReading(
  WidgetTester tester,
  AppServices services,
  Book book,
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
  await _until(
    tester,
    () => _viewport(tester)?.text.contains('合成正文 1。') ?? false,
  );
  await _tap(tester, find.byTooltip('阅读菜单'));
  await _tap(tester, find.byTooltip('下一章'));
  await _until(
    tester,
    () => _viewport(tester)?.text.contains(_trialParagraph) ?? false,
  );
}

Future<void> _verifyOriginalToolbarDraft(
  WidgetTester tester,
  BookChapterVariants variants,
) async {
  final tools = find.byTooltip('标注与笔记');
  if (tools.hitTestable().evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('阅读菜单'));
  }
  await _tap(tester, tools);
  await _tap(tester, find.text('扇动蝴蝶的翅膀'));
  final editor = find.widgetWithText(TextField, '本机试写');
  await _until(tester, () => editor.evaluate().length == 1);
  expect(tester.widget<TextField>(editor).controller!.text, _originalScene);
  expect(find.text('创建创意副本？'), findsNothing);
  await _tapActiveTrial(tester, '关闭');
  await _until(tester, () => editor.evaluate().isEmpty);
  final token = CancellationToken();
  expect(await variants.workBranches(token), isEmpty);
  expect(await variants.branches(token), isEmpty);
  expect(
    await variants.books.store.readBookValue(
      variants.book,
      BookCreativeDrafts.storageKey(variants.book),
    ),
    isNull,
  );
}

Future<void> _generateOriginalDraft(
  WidgetTester tester,
  List<String> calls,
) async {
  await _tapActiveTrial(tester, '核对试写材料');
  final scope = await _visibleTrialJson(tester);
  expect(jsonDecode(scope), {
    'startChapter': 2,
    'throughChapter': 2,
    'chaptersWithoutNotes': 1,
    'facts': <Object>[],
  });
  expect(find.widgetWithText(TextField, '设定起始章'), findsNothing);
  expect(calls, isEmpty);
  await _tapActiveTrial(tester, '给我一些选择');
  await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
  await _tapActiveTrial(tester, '预览请求');
  await _until(tester, () => find.text('查看完整请求内容').evaluate().length == 1);
  final suggestions = await _visibleConfiguredTrialJson(tester);
  expect(_guideMessage(suggestions), contains(_trialQuote));
  expect(_guideMessage(suggestions), isNot(contains(_originalScene)));
  expect(_guideMessage(suggestions), endsWith(scope));
  expect(calls, isEmpty);
  await _tapActiveTrial(tester, '确认执行一次');
  final draft = await _verifyGuidedBodyPreview(tester);
  expect(_guideMessage(draft), contains(_guideSecond));
  expect(_guideMessage(draft), isNot(contains(_guideFirst)));
  expect(_guideMessage(draft), endsWith(scope));
  expect(calls, [suggestions]);
  await _tapActiveTrial(tester, '确认执行一次');
  await _until(
    tester,
    () => find.text(_guidedModelDraft).evaluate().isNotEmpty,
  );
  expect(calls, [suggestions, draft]);
  await _tapActiveTrial(tester, '带回草稿编辑');
  await _until(tester, () => find.text('模型试写选区').evaluate().isEmpty);
}

Future<void> _acceptFirstWorkEdition(
  WidgetTester tester,
  BookChapterVariants variants,
) async {
  final token = CancellationToken();
  await _tapActiveTrial(tester, '采用到分支');
  final expected = _adoptionParagraph(_guidedModelDraft);
  await _until(tester, () => _hasWorkComparisonText(tester, expected));
  await _tap(tester, find.widgetWithText(ChoiceChip, '原作底本'));
  expect(_hasWorkComparisonText(tester, _originalBody), isTrue);
  await _tapActiveTrial(tester, '创建全书分支');
  await _until(
    tester,
    () => find.text('命名全书分支').hitTestable().evaluate().length == 1,
  );
  await _tapActiveTrial(tester, '取消');
  expect(await variants.workBranches(token), isEmpty);
  expect(await variants.branches(token), isEmpty);
  await _tapActiveTrial(tester, '采用到分支');
  await _tapActiveTrial(tester, '核对设定变更');
  await _enterWorkDraftFact(tester, '甲', '生死', '获救生还');
  await _enterWorkDraftFact(tester, '甲', '生死', '已死', perspective: '乙');
  await _tapActiveTrial(tester, '完成核对');
  expect(find.text('新增 2 条 · 废止 0 条').hitTestable(), findsOneWidget);
  expect(await variants.workBranches(token), isEmpty);
  await _tapActiveTrial(tester, '创建全书分支');
  await _changeTxtField(tester, '全书分支名称', _originalWorkName);
  await _tapActiveTrial(tester, '创建');
  await _until(
    tester,
    () => _viewport(tester)?.text.contains(expected) ?? false,
  );
  final current = tester
      .widgetList<BookReaderPage>(find.byType(BookReaderPage))
      .last;
  expect(current.initialWorkOffset, _originalBody.lastIndexOf(_trialQuote));
  final work = (await variants.workBranches(token)).single;
  expect(work.name, _originalWorkName);
  expect((await variants.workHistory(work.id, token)).single.number, 1);
  expect((await variants.branches(token)).single.name, _originalWorkName);
  await _verifyFirstWorkFacts(variants, work, token);
  final original = await BookReadingSnapshotReader(
    variants.books,
  ).readLocal(variants.book, variants.chapter, token);
  expect(original.body, _originalBody);
}

Future<void> _verifyFirstWorkFacts(
  BookChapterVariants variants,
  BookWorkBranch work,
  CancellationToken token,
) async {
  final notes = (await variants.workStory(
    work.id,
    work.head!,
    token,
    firstChapterId: variants.chapter.id,
    lastChapterId: variants.chapter.id,
  )).notes;
  expect(
    notes.map((note) => note.entry.perspective),
    unorderedEquals(['', '乙']),
  );
  final edit = (await variants.workEdition(
    work.id,
    work.head!,
    token,
  )).changed.single;
  final body = (await variants.readWorkChapter(edit, token)).modified;
  for (final note in notes) {
    expect(note.review.checked, isTrue);
    expect(note.entry.activeChapters, (first: 2, last: null));
    expect(
      note.entry.draftEvidence?.start,
      _originalBody.lastIndexOf(_trialQuote),
    );
    expect(
      readStoryTextEvidence(note.entry.draftEvidence!, body),
      _guidedModelDraft,
    );
  }
}

Future<void> _enterWorkDraftFact(
  WidgetTester tester,
  String subject,
  String property,
  String content, {
  String? perspective,
}) async {
  await _tapActiveTrial(tester, '添加设定');
  await _changeTxtField(tester, '人物或事物', subject);
  await _changeTxtField(tester, '属性或关系', property);
  if (perspective != null) {
    await _changeTxtField(tester, '知情人（可选）', perspective);
  }
  await _changeTxtField(tester, '设定内容', content);
  final checked = find.widgetWithText(CheckboxListTile, '已核对当前修订');
  await tester.ensureVisible(checked);
  await tester.pumpAndSettle();
  await _tap(tester, checked.hitTestable());
  await _tapActiveTrial(tester, '保存');
}

part of 'phase_two_work_edition_test.dart';

const _storyCitationVaultPassword = 'story-citation-vault-fixture';

void _registerStoryEvidenceTests() {
  if (!Platform.isAndroid) {
    _registerScopedWorkStoryTests();
    return;
  }
  // Keep the native foreground event across the two reader flows.
  testWidgets(
    'the Android reader locates scoped story evidence and distinguishes aliases',
    (tester) async {
      await _workContinuityRoute(tester);
      await _workStorySearchRoute(tester);
    },
    timeout: const Timeout(Duration(minutes: 6)),
  );
}

void _registerScopedWorkStoryTests() {
  _registerWorkContinuityTest();
  testWidgets(
    'story lookup combines aliases and chapter labels inside the chosen scope',
    _workStorySearchRoute,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

void _registerWorkContinuityTest() {
  testWidgets(
    'the reader checks scoped story references and locates exact chapter evidence offline',
    _workContinuityRoute,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}

Future<void> _workContinuityRoute(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-work-continuity-');
  final services = AppServices.scoped(root, AppDatabase.memory());
  final savedCounter = PerformanceCounters.enabled;
  final useInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
  try {
    if (useInput) tester.testTextInput.register();
    await _prepareTrialShelf(services);
    final fixture = await BookWorkContinuityFixture.seed(
      services,
      longCatalog: true,
    );
    PerformanceCounters.enabled = true;
    await _openContinuityBranch(tester, fixture);
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _jumpContinuity(tester, 12, BookWorkContinuityFixture.narratorQuote);
    await _verifyFuneralReport(tester);
    await _recordFuneralEvidence(tester, fixture);
    await _verifyStoryCitationRoute(tester, fixture);
    await _jumpContinuity(tester, 280, BookWorkContinuityFixture.inheritBody);
    await _verifyInheritanceReport(tester);
    final historical =
        (await fixture.variants(280).workBranches(fixture.token)).single;
    await _correctContinuitySource(tester, fixture);
    await _openContinuityReport(tester);
    await _verifyChangedStoryReference(tester);
    await _saveContinuityPlan(tester, fixture);
    final variants = fixture.variants(3000);
    final before = (await variants.workBranches(fixture.token)).single;
    await _jumpContinuity(tester, 3000, BookWorkContinuityFixture.lateBody);
    await _openContinuityReport(tester);
    expect(find.text('原作底本 · 后文尚未衔接').hitTestable(), findsOneWidget);
    await _until(
      tester,
      () =>
          find.textContaining('暂无设定或提纲记录').hitTestable().evaluate().length == 1,
      failure: () => _trialDialogState(tester),
    );
    expect(
      find.textContaining(BookWorkContinuityFixture.transfer).hitTestable(),
      findsNothing,
    );
    await _tapActiveTrial(tester, '只试写本章');
    final draft = find.widgetWithText(TextField, '本机试写');
    await _until(tester, () => draft.hitTestable().evaluate().length == 1);
    expect(
      tester.widget<TextField>(draft).controller?.text,
      BookWorkContinuityFixture.lateBody,
    );
    await _tapActiveTrial(tester, '关闭');
    expect(await variants.workBranches(fixture.token), [before]);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    debugPrintSynchronously('ZP_WORK_CONTINUITY_12_280_3000_VERIFIED');
    await _verifyHistoricalStoryCitation(tester, fixture, historical, before);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    if (useInput) tester.testTextInput.unregister();
    PerformanceCounters.enabled = savedCounter;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _verifyChangedStoryReference(WidgetTester tester) async {
  await _includeEarlierStory(tester);
  const transfer = BookWorkContinuityFixture.transfer;
  await _openContinuityReasons(tester, _continuityNote('第 280 章', transfer));
  expect(find.textContaining('所用设定已变化'), findsOneWidget);
  await _tapActiveTrial(tester, '关闭');
  await _expectStorySearch(tester, '印信 甲', []);
  await _tap(
    tester,
    await _revealStageControl(tester, find.byType(FilterChip)),
  );
  await _verifyStorySearchResults(tester, []);
  await _tapActiveTrial(tester, '关闭');
  await _openContinuityReport(tester);
}

Future<void> _verifyHistoricalStoryCitation(
  WidgetTester tester,
  BookWorkContinuityFixture fixture,
  BookWorkBranch historical,
  BookWorkBranch current,
) async {
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  await tester.pumpWidget(const SizedBox.shrink());
  final services = fixture.services;
  final store = services.books.store;
  await store.vault.create(_storyCitationVaultPassword);
  await store.moveToVault(fixture.book);
  await _openContinuityBranch(
    tester,
    fixture,
    branch: historical,
    private: true,
  );
  const quote = BookWorkContinuityFixture.narratorQuote;
  final revisions = fixture.variants(280);

  await _jumpContinuity(tester, 12, quote);
  final offset = _viewport(tester)!.text.indexOf(quote);
  await _jumpContinuity(tester, 280, BookWorkContinuityFixture.inheritBody);
  await _openContinuityReport(tester);
  await _includeEarlierStory(tester);
  await _openContinuityReasons(
    tester,
    _continuityNote('第 12 章', BookWorkContinuityFixture.dead),
  );
  await _locateStoryCitation(tester, quote, offset);
  final reader = tester.widget<BookReaderPage>(
    find.byType(BookReaderPage).last,
  );
  expect(reader.workReading?.live?.revision, historical.head);
  expect(await revisions.workBranches(fixture.token), [current]);

  await _jumpContinuity(tester, 280, BookWorkContinuityFixture.inheritBody);
  await _openContinuityReport(tester);
  await _includeEarlierStory(tester);
  await _openContinuityReasons(
    tester,
    _continuityNote('第 12 章', BookWorkContinuityFixture.dead),
  );
  final locate = find.text('定位正文证据');
  await _revealStageControl(tester, locate);
  expect(locate.hitTestable(), findsOneWidget);
  expect(find.widgetWithText(SelectableText, quote), findsOneWidget);
  services.lockOpenBookVault();
  await _until(
    tester,
    () =>
        locate.hitTestable().evaluate().isEmpty &&
        find.text('私密内容已锁定').hitTestable().evaluate().isNotEmpty &&
        _viewport(tester) == null,
    failure: () => _trialDialogState(tester),
  );
  expect(
    find.widgetWithText(SelectableText, quote).hitTestable(),
    findsNothing,
  );
  expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
  debugPrintSynchronously(
    'ZP_WORK_STORY_CITATION_ACCESS_VERIFIED historical=true locked=true network=0',
  );
}

Future<void> _verifyStoryCitationRoute(
  WidgetTester tester,
  BookWorkContinuityFixture fixture,
) async {
  final variants = fixture.variants(12);
  final before = await variants.workBranches(fixture.token);
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  await _openContinuityReport(tester);
  await _openContinuityReasons(tester, _continuityNote('第 12 章', '乙到场'));
  const repeated = '葬礼😊';
  final body = _viewport(tester)!.text;
  final last = body.lastIndexOf(repeated);
  expect(last, greaterThan(body.indexOf(repeated)));
  await _locateStoryCitation(tester, repeated, last);

  await _jumpContinuity(tester, 280, BookWorkContinuityFixture.inheritBody);
  await _openContinuityReport(tester);
  await _expectStorySearch(tester, '印信 甲', []);
  await _tap(
    tester,
    await _revealStageControl(tester, find.byType(FilterChip)),
  );
  await _verifyStorySearchResults(tester, []);
  await _includeEarlierStory(tester);
  const transfer = BookWorkContinuityFixture.transfer;
  await _verifyStorySearchResults(tester, [transfer]);
  final note = _continuityNote('第 280 章', transfer);
  await _revealContinuityNote(tester, note);
  final subtitle = tester.widget<ListTile>(note).subtitle! as Text;
  expect(subtitle.data, contains('关联依据 第 12 章'));
  expect(subtitle.data, contains('依赖待核对'));
  await _openContinuityReasons(tester, note);
  await _tap(tester, await _revealStageControl(tester, find.text('查看匹配依据')));
  const quote = BookWorkContinuityFixture.narratorQuote;
  final citation = find.byWidgetPredicate(
    (w) => w is SelectableText && w.data == quote,
  );
  await _until(tester, () => citation.evaluate().length == 1);
  await _locateStoryCitation(tester, quote, body.indexOf(quote));
  expect(_viewport(tester)?.text, body);
  expect(await variants.workBranches(fixture.token), before);
  expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
  debugPrintSynchronously(
    'ZP_WORK_STORY_CITATION_VERIFIED repeat=2 source=12 target=280 scope=true '
    'pending=true sameEdition=true network=0',
  );
}

Future<void> _locateStoryCitation(
  WidgetTester tester,
  String quote,
  int start,
) async {
  const label = '定位正文证据';
  expect(start, isNonNegative);
  await _revealStageControl(tester, find.text(label));
  await _tapActiveTrial(tester, label);
  final range = TextRange(start: start, end: start + quote.length);
  await _until(
    tester,
    () => _viewport(tester)?.highlight == range,
    failure: () =>
        '${_trialDialogState(tester)} highlight=${_viewport(tester)?.highlight}',
  );
  expect(_viewport(tester)?.text.substring(range.start, range.end), quote);
}

Future<void> _openContinuityBranch(
  WidgetTester tester,
  BookWorkContinuityFixture fixture, {
  BookWorkBranch? branch,
  bool private = false,
}) async {
  final selected = branch ?? fixture.rescued;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: BooksPage(
          services: fixture.services,
          kind: BookKind.text,
          initialTab: 1,
        ),
      ),
    ),
  );
  if (private) {
    await _tap(tester, find.text('全部书籍'));
    await _tap(tester, find.text('私密书架'));
    final password = find.byType(TextField).hitTestable();
    await _until(
      tester,
      () =>
          find.text('进入私密书架').hitTestable().evaluate().length == 1 &&
          password.evaluate().length == 1,
    );
    await tester.enterText(password, _storyCitationVaultPassword);
    await _tapActiveTrial(tester, '解锁');
  }
  await _tap(tester, find.text(fixture.book.title));
  if (private) {
    await _tapActiveTrial(tester, '阅读分支');
  } else {
    await _tapActiveTrial(tester, '开始阅读');
    await _tap(tester, find.byTooltip('阅读菜单'));
    await _tap(tester, find.byTooltip('标注与笔记'));
    await _tap(tester, find.text('本章版本'));
    await _tap(tester, find.text('全书分支'));
  }
  await _tap(
    tester,
    find.widgetWithText(ListTile, BookWorkContinuityFixture.branchName),
  );
  await _tap(tester, find.widgetWithText(ListTile, '版本 ${selected.count}'));
  await _tapActiveTrial(tester, '阅读此版本');
  await _until(tester, () {
    final readers = tester.widgetList<BookReaderPage>(
      find.byType(BookReaderPage),
    );
    return readers.lastOrNull?.workReading?.live?.revision == selected.head &&
        _viewport(tester) != null;
  });
  if (Platform.isAndroid) _resumeTrialFixture(tester);
}

Future<({Duration filter, Duration open})> _jumpContinuity(
  WidgetTester tester,
  int number,
  String text, {
  String? title,
  bool expectFirstMatch = false,
  VoidCallback? onChapterPress,
}) async {
  if (find.byTooltip('章节目录').hitTestable().evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('阅读菜单'));
  }
  await _tap(tester, find.byTooltip('章节目录'));
  final search = find.widgetWithText(TextField, '筛选章节');
  await _until(tester, () => search.hitTestable().evaluate().length == 1);
  final watch = Stopwatch()..start();
  await tester.enterText(search.hitTestable(), '第 $number 章');
  await tester.pump();
  final target = find.widgetWithText(ListTile, title ?? '第 $number 章');
  if (expectFirstMatch) expect(target.hitTestable(), findsOneWidget);
  var filter = Duration.zero;
  await _tap(
    tester,
    target,
    beforePress: () {
      filter = watch.elapsed;
      onChapterPress?.call();
    },
  );
  await _until(tester, () => _viewport(tester)?.text.contains(text) ?? false);
  return (filter: filter, open: watch.elapsed - filter);
}

Future<void> _openContinuityReport(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('本章衔接'));
  await _until(
    tester,
    () => find.text('查阅所选章节').hitTestable().evaluate().length == 1,
  );
}

Future<void> _includeEarlierStory(WidgetTester tester) async {
  await _changeTxtField(tester, '起始章序号', '1');
  await _tapActiveTrial(tester, '查阅所选章节');
}

Finder _continuityNote(String chapter, String value) =>
    find.byWidgetPredicate((widget) {
      if (widget is! ListTile || widget.subtitle is! Text) return false;
      final text = (widget.subtitle as Text).data ?? '';
      return text.startsWith('$chapter ·') && text.endsWith('\n$value');
    });

Future<void> _revealContinuityNote(WidgetTester tester, Finder note) async {
  final dialog = find.ancestor(
    of: find.text('查阅所选章节'),
    matching: find.byType(AlertDialog),
  );
  final scrollable = find.descendant(
    of: find.descendant(of: dialog, matching: find.byType(ListView)),
    matching: find.byType(Scrollable),
  );
  await _until(
    tester,
    () => scrollable.evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
  if (note.evaluate().isEmpty) {
    final position = tester.state<ScrollableState>(scrollable).position;
    position.jumpTo(position.minScrollExtent);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(note, 80, scrollable: scrollable);
  }
  await tester.ensureVisible(note);
  await tester.pumpAndSettle();
}

Future<void> _openContinuityReasons(WidgetTester tester, Finder note) async {
  await _revealContinuityNote(tester, note);
  final action = find.descendant(of: note, matching: find.byTooltip('查看衔接依据'));
  await _until(tester, () => action.evaluate().length == 1);
  await tester.ensureVisible(action);
  await _tap(tester, action);
  await _until(
    tester,
    () => find.text('衔接依据').hitTestable().evaluate().length == 1,
  );
}

Future<void> _verifyFuneralReport(WidgetTester tester) async {
  await _openContinuityReport(tester);
  expect(find.text('原作底本 · 后文尚未衔接').hitTestable(), findsOneWidget);
  final narrator = _continuityNote('第 12 章', BookWorkContinuityFixture.dead);
  final belief = _continuityNote('第 12 章', BookWorkContinuityFixture.believed);
  await _until(tester, () => narrator.evaluate().length == 1);
  expect(
    (tester.widget<ListTile>(narrator).subtitle as Text).data,
    isNot(contains('可能冲突')),
  );
  await _includeEarlierStory(tester);
  await _revealContinuityNote(tester, narrator);
  expect(
    (tester.widget<ListTile>(narrator).subtitle as Text).data,
    contains('可能冲突'),
  );
  await _revealContinuityNote(tester, belief);
  expect(
    (tester.widget<ListTile>(belief).subtitle as Text).data,
    contains('已核对'),
  );
  await _openContinuityReasons(tester, narrator);
  expect(find.text('可能冲突 · 第 1 章').hitTestable(), findsOneWidget);
  await _until(
    tester,
    () =>
        find
            .widgetWithText(
              SelectableText,
              BookWorkContinuityFixture.narratorQuote,
            )
            .hitTestable()
            .evaluate()
            .length ==
        1,
  );
  await _openStoryImpact(tester);
  expect(find.text('1 章 · 1 条引用'), findsOneWidget);
  expect(find.textContaining('第 280 章'), findsNothing);
  await _tapActiveTrial(tester, '关闭');
  await _tapActiveTrial(tester, '关闭');
  await _tapActiveTrial(tester, '关闭');
}

Future<void> _recordFuneralEvidence(
  WidgetTester tester,
  BookWorkContinuityFixture fixture,
) async {
  if (Platform.isAndroid) _resumeTrialFixture(tester);
  const quote = '葬礼😊';
  await _selectLastQuote(
    tester,
    find.textContaining(
      '${BookWorkContinuityFixture.funeralQuote}。${BookWorkContinuityFixture.narratorQuote}',
      findRichText: true,
    ),
    quote,
    '记录设定依据',
  );
  await _enterWorkDraftFact(tester, '葬礼', '到场', '乙到场');
  final variants = fixture.variants(12);
  await _until(
    tester,
    () => find.text('本章衔接').hitTestable().evaluate().isEmpty,
  );
  await tester.pumpAndSettle();
  final branch = (await variants.workBranches(fixture.token)).single;
  final reading = await fixture.reading(branch);
  final note = (await reading.storyIndex(
    12,
    12,
    fixture.token,
  )).notes.singleWhere((item) => item.entry.content == '乙到场');
  expect(await reading.storyEvidence(note, fixture.token), quote);
  expect(
    note.entry.draftEvidence?.start,
    BookWorkContinuityFixture.funeralBody.lastIndexOf(quote),
  );
  expect(
    (await reading.read(variants.chapter, fixture.token)).adopted,
    isFalse,
  );
}

Future<void> _verifyInheritanceReport(WidgetTester tester) async {
  await _openContinuityReport(tester);
  final transfer = _continuityNote(
    '第 280 章',
    BookWorkContinuityFixture.transfer,
  );
  await _openContinuityReasons(tester, transfer);
  expect(find.text('所选范围内缺少依据').hitTestable(), findsOneWidget);
  await _tapActiveTrial(tester, '关闭');
  await _includeEarlierStory(tester);
  await _openContinuityReasons(tester, transfer);
  expect(
    find.textContaining(BookWorkContinuityFixture.noHeir).hitTestable(),
    findsOneWidget,
  );
  expect(
    find.textContaining(BookWorkContinuityFixture.dead).hitTestable(),
    findsOneWidget,
  );
  await _tapActiveTrial(tester, '关闭');
}

Future<void> _openStoryImpact(WidgetTester tester) async {
  await _tapActiveTrial(tester, '查看受影响章节');
  await _until(
    tester,
    () => find.text('受影响章节').hitTestable().evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
}

Future<void> _correctContinuitySource(
  WidgetTester tester,
  BookWorkContinuityFixture fixture,
) async {
  final source = _continuityNote('第 12 章', BookWorkContinuityFixture.dead);
  final variants = fixture.variants(280);
  final token = fixture.token;
  final original = (await variants.workBranches(token)).single;
  await _openContinuityReasons(tester, source);
  await _openStoryImpact(tester);
  expect(find.text('2 章 · 2 条引用'), findsOneWidget);
  expect(find.textContaining('直接依赖此设定'), findsOneWidget);
  expect(find.textContaining('间接依赖'), findsOneWidget);
  expect(find.textContaining('第 3000 章'), findsNothing);
  await _tapActiveTrial(tester, '关闭');
  await _tapActiveTrial(tester, '关闭');
  await _revealContinuityNote(tester, source);
  await _tap(
    tester,
    find.descendant(of: source, matching: find.byTooltip('锁定条目')),
  );
  await _tapActiveTrial(tester, '取消修改');
  expect(await variants.workBranches(token), [original]);

  const replacement = '更正前文所记，甲在葬礼后返回。';
  await _revealContinuityNote(tester, source);
  await _tap(tester, source);
  await _changeTxtField(tester, '设定内容', replacement);
  await _tapActiveTrial(tester, '保存');
  expect(await variants.workBranches(token), [original]);
  await _until(
    tester,
    () => find.text('修改前核对影响').hitTestable().evaluate().length == 1,
  );
  expect(find.textContaining('修改前的版本 ${original.count}'), findsOneWidget);
  await _tapActiveTrial(tester, '核对影响后保存');
  await _until(
    tester,
    () => find.text('查阅所选章节').hitTestable().evaluate().isEmpty,
  );
  await tester.pumpAndSettle();
  final modified = (await variants.workBranches(token)).single;
  expect(modified.count, original.count + 1);
  final saved = await fixture.reading(modified);
  final current = await saved.storyIndex(1, 280, token);
  final corrected = current.notes.singleWhere(
    (note) => note.entry.content == replacement,
  );
  final affected = workStoryImpact(corrected, current);
  expect(affected.map((link) => link.note.review.dependencyNeedsReview), [
    true,
    true,
  ]);
  final history = await fixture.reading(original);
  final old = await history.storyIndex(12, 12, token);
  final prior = old.notes.singleWhere(
    (note) => note.entry.id == corrected.entry.id,
  );
  expect(prior.entry.content, BookWorkContinuityFixture.dead);
  final reference = affected.first.note.entry.dependencies[corrected.entry.id];
  expect(reference, prior.entry.digest);
  expect(reference, isNot(corrected.entry.digest));
  debugPrintSynchronously('ZP_WORK_STORY_IMPACT_SCOPE_AND_REVISION_VERIFIED');
}

Future<void> _saveContinuityPlan(
  WidgetTester tester,
  BookWorkContinuityFixture fixture,
) async {
  await _tapActiveTrial(tester, '阶段提纲');
  await _changeTxtField(tester, '提纲名称', '核清印信继承');
  await _changeTxtField(tester, '提纲内容', '在查明继承资格前由郡守保管印信。');
  await _changeTxtField(tester, '结束章（含）', '282');
  await _tapActiveTrial(tester, '保存');
  await _until(
    tester,
    () => find.text('本章衔接').hitTestable().evaluate().isEmpty,
  );
  await tester.pumpAndSettle();
  final variants = fixture.variants(280);
  final branch = (await variants.workBranches(fixture.token)).single;
  final reading = await fixture.reading(branch);
  final plan = (await reading.storyIndex(
    280,
    280,
    fixture.token,
  )).notes.singleWhere((item) => item.entry.kind == BookStoryEntryKind.outline);
  expect(plan.entry.activeChapters, (first: 280, last: 282));
  expect(
    (await reading.read(variants.chapter, fixture.token)).adopted,
    isFalse,
  );
}

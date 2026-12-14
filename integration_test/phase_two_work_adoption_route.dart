part of 'phase_two_work_edition_test.dart';

const _adoptionOriginal = '未改的原作前段。\n\n$_trialParagraph';
const _adoptionText = '灯光跳动🙂';
const _adoptionAlternate = '潮水转向🌊';
const _adoptionFork = '潮声支线';
const _shipSignal = '船灯 · 信号';

Future<void> _acceptLiveWorkDraft(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-work-adoption-');
  final services = AppServices.scoped(root, AppDatabase.memory());
  final useInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
  final savedCounter = PerformanceCounters.enabled;
  try {
    if (useInput) tester.testTextInput.register();
    await _prepareTrialShelf(services);
    final (book, chapters) = await _seedBook(
      services,
      secondBody: _adoptionOriginal,
    );
    final token = CancellationToken();
    final variants = BookChapterVariants(services.books, book, chapters[1]);
    final initial = await variants.saveWorkStoryEntry(
      expected: (await variants.workBranches(token)).single,
      chapterId: variants.chapter.id,
      entry: const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '船灯',
        property: '信号',
        content: '召回',
        checked: true,
      ),
      entryDigest: null,
      token: token,
    );
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _openLiveWorkTrial(tester, services, book, initial.count);
    final preview = _adoptionParagraph(_adoptionText);
    await _openWorkAdoption(tester, _adoptionText);
    await _verifyWorkAdoptionComparison(tester, preview);
    await _tapActiveTrial(tester, '取消');
    expect(await variants.workBranches(token), [initial]);

    await _tapActiveTrial(tester, '采用到分支');
    await _reviewLiveDraftFacts(tester, variants, initial, token);
    await _tapActiveTrial(tester, '采用到当前分支');
    await _until(
      tester,
      () => _viewport(tester)?.text.contains(preview) ?? false,
    );
    final accepted = (await variants.workBranches(token)).single;
    expect(accepted.count, initial.count + 1);
    final applied = await _shipNotes(variants, accepted, token);
    expect(
      applied.singleWhere((entry) => entry.content == '召回').retiredFrom,
      2,
    );
    expect(
      applied.singleWhere((entry) => entry.content == '启航').activeAt(2),
      isTrue,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await _until(
      tester,
      () => _viewport(tester)?.text.contains(_trialParagraph) ?? false,
    );
    await _openWorkAdoption(tester, _adoptionAlternate);
    await _acceptHistoricalDraft(tester);
    await _until(
      tester,
      () =>
          _viewport(
            tester,
          )?.text.contains(_adoptionParagraph(_adoptionAlternate)) ??
          false,
    );
    final branches = await variants.workBranches(token);
    expect(branches, contains(accepted));
    final fork = branches.singleWhere((item) => item.name == _adoptionFork);
    expect(fork.fork?.revision, initial.head);
    expect((await variants.workHistory(fork.id, token))[1].id, initial.head);
    expect(
      (await _shipNotes(variants, fork, token)).single.retiredFrom,
      isNull,
    );
    final original = await BookReadingSnapshotReader(
      services.books,
    ).readLocal(book, chapters[1], token);
    expect(original.body, _adoptionOriginal);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    debugPrintSynchronously('ZP_WORK_DRAFT_ADOPTION_VERIFIED');
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    if (useInput) tester.testTextInput.unregister();
    PerformanceCounters.enabled = savedCounter;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<List<BookStoryEntry>> _shipNotes(
  BookChapterVariants variants,
  BookWorkBranch branch,
  CancellationToken token,
) async {
  final index = await variants.workStory(
    branch.id,
    branch.head!,
    token,
    firstChapterId: variants.chapter.id,
    lastChapterId: variants.chapter.id,
  );
  return index.notes.map((note) => note.entry).toList();
}

Future<void> _reviewLiveDraftFacts(
  WidgetTester tester,
  BookChapterVariants variants,
  BookWorkBranch initial,
  CancellationToken token,
) async {
  await _tapActiveTrial(tester, '核对设定变更');
  await _toggleShipRetirement(tester);
  await _tapActiveTrial(tester, '取消');
  expect(
    (await _shipNotes(variants, initial, token)).single.retiredFrom,
    isNull,
  );
  await _tapActiveTrial(tester, '核对设定变更');
  await _enterWorkDraftFact(tester, '船灯', '信号', '启航');
  expect(find.textContaining('可能冲突').hitTestable(), findsOneWidget);
  await _toggleShipRetirement(tester);
  expect(find.textContaining('可能冲突').hitTestable(), findsNothing);
  await _tapActiveTrial(tester, '完成核对');
  expect(find.text('新增 1 条 · 废止 1 条').hitTestable(), findsOneWidget);
  expect(await variants.workBranches(token), [initial]);
}

Future<void> _toggleShipRetirement(WidgetTester tester) async {
  final expansion = find.widgetWithText(ExpansionTile, '废止本章设定');
  await tester.ensureVisible(expansion);
  await _tap(tester, expansion);
  await tester.pumpAndSettle();
  final entry = find.widgetWithText(CheckboxListTile, _shipSignal);
  await tester.ensureVisible(entry);
  await _tap(tester, entry.hitTestable());
  await tester.pumpAndSettle();
}

String _adoptionParagraph(String draft) => '船尾$_trialQuote，转头又见$draft。';

Future<void> _openWorkAdoption(WidgetTester tester, String draft) async {
  if (Platform.isAndroid) {
    _resumeTrialFixture(tester);
    await tester.pumpAndSettle();
  }
  await _selectLastQuote(
    tester,
    find.textContaining(_trialParagraph, findRichText: true),
    _trialQuote,
    '创意改写',
  );
  await _changeTxtField(tester, '本机试写', draft);
  await _tapActiveTrial(tester, '采用到分支');
  await _until(
    tester,
    () => find.text('对照并采用试写').hitTestable().evaluate().isNotEmpty,
  );
}

Future<void> _verifyWorkAdoptionComparison(
  WidgetTester tester,
  String draft,
) async {
  expect(_hasWorkComparisonText(tester, draft), isTrue);
  await _tap(tester, find.widgetWithText(ChoiceChip, '原作底本'));
  expect(_hasWorkComparisonText(tester, _adoptionOriginal), isTrue);
  await _tap(tester, find.widgetWithText(ChoiceChip, '所读版本'));
  expect(
    _hasWorkComparisonText(tester, '回退前的第二章改写。\n\n$_trialParagraph'),
    isTrue,
  );
}

bool _hasWorkComparisonText(WidgetTester tester, String value) => tester
    .widgetList<SelectableText>(find.byType(SelectableText).hitTestable())
    .map((text) => text.data ?? text.textSpan?.toPlainText())
    .any((text) => text?.contains(value) ?? false);

Future<void> _acceptHistoricalDraft(WidgetTester tester) async {
  expect(find.text('采用到当前分支').hitTestable(), findsNothing);
  await _tapActiveTrial(tester, '另存为新分支');
  await _changeTxtField(tester, '全书分支名称', _adoptionFork);
  await _tapActiveTrial(tester, '创建');
}

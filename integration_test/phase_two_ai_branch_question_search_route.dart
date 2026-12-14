part of 'phase_two_work_edition_test.dart';

const _searchBranchName = '青铜徽分支';
const _branchSearchQuote = '青铜徽改为暗号🙂';
const _branchSearchBody =
    '北门写着$_branchSearchQuote。\n\n城楼又写着$_branchSearchQuote。';
const _newBranchSearchBody = '最新版改用白纸折成的灯罩。';
const _newOriginalSearchBody = '后来下载的末章介绍木制岗亭。';

Future<void> verifyAiBranchQuestionSearch(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-branch-search-');
  final sent = <String>[];
  final services = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/branch-search.sqlite')),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        sent.add(request.jsonBody);
        return chatCompletionFixture(
          _crossChapterAnswer(_foundNumber, _branchSearchQuote, 2),
        );
      },
    ),
  );
  final counters = PerformanceCounters.enabled;
  try {
    await _prepareTrialShelf(services);
    final book = await _seedSearchCorpus(services);
    await _prepareHistoricalQuestionBranch(services, book);
    await _bindWorkbenchTrial(services, false);
    PerformanceCounters.enabled = true;
    int requests() => PerformanceCounters.snapshot()['network.started'] ?? 0;
    final began = requests();
    await _openHistoricalQuestionBranch(tester, services, book);
    final readMs = await _verifyBranchSearchCitation(tester, sent);
    final whole = await _verifyWholeBranchQuestionSearch(tester);
    expect(sent, hasLength(1));
    expect(requests(), began);
    debugPrintSynchronously(
      'ZP_AI_BRANCH_QUESTION_SEARCH_VERIFIED version=1 head=2 covered=9999 '
      'cutoff=50 adopted=true occurrence=2 wholePreview=10000 currentIgnored=true '
      'requests=1 network=0 readMs=$readMs wholeMs=${whole.elapsed} '
      'wholeQueries=${whole.queries}',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    PerformanceCounters.enabled = counters;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _prepareHistoricalQuestionBranch(
  AppServices services,
  Book book,
) async {
  final books = services.books;
  final chapters = (await books.store.entry(book))!.chapters;
  final selected = chapters[_foundNumber - 1];
  final token = CancellationToken();
  final snapshot = await BookReadingSnapshotReader(
    books,
  ).readLocal(book, selected, token);
  final variants = BookChapterVariants(books, book, selected);
  final first = await variants.adoptOriginalWorkDraft(
    anchor: snapshot.chapterAnchor(0, snapshot.body.length),
    draft: _branchSearchBody,
    name: _searchBranchName,
    token: token,
  );
  final pinned = await variants.openWorkVersion(first.id, first.head, token);
  final reading = BookWorkReading.fromWork(
    variants: variants,
    branch: pinned.branch,
    revision: pinned.revision,
    edition: pinned.edition,
  );
  final body = (await reading.read(selected, token)).body;
  expect(body, _branchSearchBody);
  final second = await variants.adoptWorkDraft(
    branchId: first.id,
    edition: first.head!,
    anchor: workDraftChapter(
      book.id,
      selected.id,
      reading.scope,
      body,
    ).anchor(selected.id, 0, body.length),
    draft: _newBranchSearchBody,
    token: token,
  );
  expect(second.count, 2);
  final last = chapters.last;
  final proof = (await books.store.provenText(book, last))!.evidence;
  final lease = books.downloadGuard.lease();
  await books.store.saveProvenText(
    book,
    last,
    _newOriginalSearchBody,
    proof,
    () => books.downloadGuard.validate(proof, expected: lease),
  );
  expect(
    (await books.store.provenText(book, last))?.body,
    _newOriginalSearchBody,
  );
  expect((await reading.read(last, token)).body, _lastSearchBody);
}

Future<void> _openHistoricalQuestionBranch(
  WidgetTester tester,
  AppServices services,
  Book book,
) async {
  await _pumpAiWorkbenchShelf(tester, services);
  await _tap(tester, find.text(book.title));
  await _tapActiveTrial(tester, '阅读分支');
  await _tap(tester, find.widgetWithText(ListTile, _searchBranchName));
  await _tap(tester, find.widgetWithText(ListTile, '版本 1'));
  await _tapActiveTrial(tester, '阅读此版本');
  await _until(
    tester,
    () => _viewport(tester)?.text.contains('合成正文 1。') ?? false,
  );
}

Future<void> _openBranchQuestionSearch(WidgetTester tester) async {
  final workbench = find.byTooltip('AI 工作台');
  if (workbench.hitTestable().evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('阅读菜单'));
  }
  await _tap(tester, workbench);
  await _openQuestionSearch(tester);
}

Future<int> _verifyBranchSearchCitation(
  WidgetTester tester,
  List<String> sent,
) async {
  await _openBranchQuestionSearch(tester);
  await _stageField(tester, '最后读完的章号', '50');
  await _stageField(tester, '检索关键词', _searchWords);
  await _tapActiveTrial(tester, '检索离线正文');
  final readMs = await _waitQuestionSearch(tester, '可检索 49 / 50 章 · 命中 1 章');
  expect(find.textContaining(_futureMarker), findsNothing);
  expect(find.textContaining(_oldCacheMarker), findsNothing);
  await _selectQuestionSearchHit(tester, _foundNumber);
  await _stageField(tester, _crossInput, '北门和城楼写了什么？');
  final preview = await _previewWorkbenchQuestionMaterial(tester);
  final source = (preview['sources'] as List).single;
  expect(source['chapter'], _foundNumber);
  expect(source['text'], _branchSearchBody);
  expect(sent, isEmpty);
  await _tapActiveTrial(tester, '确认执行一次');
  await _visitCrossChapterCitation(
    tester,
    _branchSearchQuote,
    secondOccurrence: true,
  );
  expect(_workbenchQuestionMaterial(sent.single), preview);
  return readMs;
}

Future<_QuestionSearchTiming> _verifyWholeBranchQuestionSearch(
  WidgetTester tester,
) async {
  await _openBranchQuestionSearch(tester);
  await _tap(tester, find.widgetWithText(ChoiceChip, '整本离线'));
  expect(find.text('整本离线检索可能包含尚未读到的情节。'), findsOneWidget);
  await _stageField(tester, '检索关键词', _searchWords);
  int queries() => PerformanceCounters.snapshot()['db.queries'] ?? 0;
  final before = queries();
  await _tapActiveTrial(tester, '检索离线正文');
  final elapsed = await _waitQuestionSearch(
    tester,
    '可检索 9999 / 10000 章 · 命中 2 章',
  );
  final count = queries() - before;
  expect(count, lessThan(4000));
  await _selectQuestionSearchHit(tester, _lastNumber);
  await _stageField(tester, _crossInput, '初版末章保存了什么线索？');
  final preview = await _previewWorkbenchQuestionMaterial(tester);
  final source = (preview['sources'] as List).single;
  expect(source['chapter'], _lastNumber);
  expect(source['text'], _lastSearchBody);
  await _tapActiveTrial(tester, '关闭');
  return (elapsed: elapsed, queries: count);
}

part of 'phase_two_work_edition_test.dart';

const _foundNumber = 24;
const _lastNumber = 10000;
const _searchQuote = '青铜徽🙂';
const _searchWords = '青铜徽';
const _oldCacheMarker = '仅旧缓存的命中';
const _futureMarker = '后续章节独有线索';
const _lastSearchBody = '$_futureMarker包含$_searchQuote。';

Future<void> verifyAiQuestionSearch(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp(
    'zero-ai-question-search-',
  );
  final sent = <String>[];
  final services = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/questions.sqlite')),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        sent.add(request.jsonBody);
        return chatCompletionFixture(
          _crossChapterAnswer(_foundNumber, _searchQuote, 2),
        );
      },
    ),
  );
  final counters = PerformanceCounters.enabled;
  try {
    await _prepareTrialShelf(services);
    final book = await _seedSearchCorpus(services);
    await _bindWorkbenchTrial(services, false);
    PerformanceCounters.enabled = true;
    int requests() => PerformanceCounters.snapshot()['network.started'] ?? 0;
    final began = requests();
    await _pumpAiWorkbenchShelf(tester, services);
    await _tap(tester, find.text(book.title));
    await _tap(tester, find.widgetWithText(OutlinedButton, 'AI 工作台'));
    await _openQuestionSearch(tester);
    await _stageField(tester, '最后读完的章号', '50');
    await _stageField(tester, '检索关键词', _searchWords);
    await _tapActiveTrial(tester, '检索离线正文');
    final readMs = await _waitQuestionSearch(tester, '可检索 49 / 50 章 · 命中 1 章');
    expect(find.textContaining(_oldCacheMarker), findsNothing);
    expect(find.textContaining(_futureMarker), findsNothing);
    expect(sent, isEmpty);
    await _selectQuestionSearchHit(tester, _foundNumber);
    expect(
      find.text('已读范围 · 截至第 50 章 · 已选 1 章 · 章号 $_foundNumber'),
      findsOneWidget,
    );
    await _stageField(tester, _crossInput, '已读情节里反复出现的东西是什么？');
    final preview = await _previewWorkbenchQuestionMaterial(tester);
    final sources = preview['sources'] as List;
    expect(sources, hasLength(1));
    expect(sources.single['chapter'], _foundNumber);
    expect(
      sources.single['text'],
      contains('$_searchQuote。北门又发现$_searchQuote'),
    );
    expect(sources.single['text'], isNot(contains('章首不在检索片段')));
    expect(sources.single['excerpt'], isTrue);
    expect(sent, isEmpty);
    await _tapActiveTrial(tester, '确认执行一次');
    await _visitCrossChapterCitation(
      tester,
      _searchQuote,
      secondOccurrence: true,
    );
    expect(_workbenchQuestionMaterial(sent.single), preview);
    final whole = await _verifyWholeQuestionSearch(tester);
    expect(sent, hasLength(1));
    expect(requests(), began);
    debugPrintSynchronously(
      'ZP_AI_QUESTION_SEARCH_VERIFIED covered=9999 cutoff=50 excerpt=true occurrence=2 requests=1 '
      'wholePreview=10000 canceledDispatch=0 network=0 '
      'readMs=$readMs wholeMs=${whole.first.elapsed} wholeQueries=${whole.first.queries} '
      'repeatMs=${whole.repeat.elapsed} repeatQueries=${whole.repeat.queries}',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    PerformanceCounters.enabled = counters;
    await services.close();
    await root.delete(recursive: true);
  }
}

typedef _QuestionSearchTiming = ({int elapsed, int queries});

Future<({_QuestionSearchTiming first, _QuestionSearchTiming repeat})>
_verifyWholeQuestionSearch(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('AI 工作台'));
  await _openQuestionSearch(tester);
  await _tap(tester, find.widgetWithText(ChoiceChip, '整本离线'));
  expect(find.text('整本离线检索可能包含尚未读到的情节。'), findsOneWidget);
  await _stageField(tester, '检索关键词', _searchWords);
  await _tapActiveTrial(tester, '检索离线正文');
  await _tapActiveTrial(tester, '取消检索');
  expect(find.textContaining('可检索 '), findsNothing);
  final first = await _measureWholeQuestionSearch(
    tester,
    _searchWords,
    matches: 2,
  );
  await _revealStageControl(
    tester,
    find.widgetWithText(CheckboxListTile, '第 10000 章 · 第 10000 章'),
  );
  expect(find.textContaining(_futureMarker), findsOneWidget);
  expect(find.textContaining(_oldCacheMarker), findsNothing);
  await _revealStageControl(tester, find.widgetWithText(TextField, '检索关键词'));
  final repeat = await _measureWholeQuestionSearch(
    tester,
    _futureMarker,
    matches: 1,
  );
  expect(
    find.widgetWithText(CheckboxListTile, '第 24 章 · 第 24 章'),
    findsNothing,
  );
  await _selectQuestionSearchHit(tester, _lastNumber);
  expect(find.text('整本离线检索 · 已选 1 章 · 章号 $_lastNumber'), findsOneWidget);
  await _stageField(tester, _crossInput, '整本检索在最后一章找到什么线索？');
  final preview = await _previewWorkbenchQuestionMaterial(tester);
  final sources = preview['sources'] as List;
  expect(sources, hasLength(1));
  expect(sources.single['chapter'], _lastNumber);
  expect(sources.single['text'], _lastSearchBody);
  await _tapActiveTrial(tester, '关闭');
  return (first: first, repeat: repeat);
}

Future<_QuestionSearchTiming> _measureWholeQuestionSearch(
  WidgetTester tester,
  String words, {
  required int matches,
}) async {
  await _stageField(tester, '检索关键词', words);
  int queries() => PerformanceCounters.snapshot()['db.queries'] ?? 0;
  final before = queries();
  await _tapActiveTrial(tester, '检索离线正文');
  final elapsed = await _waitQuestionSearch(
    tester,
    '可检索 9999 / 10000 章 · 命中 $matches 章',
  );
  final count = queries() - before;
  expect(count, lessThan(3000));
  return (elapsed: elapsed, queries: count);
}

Future<void> _verifyAdoptedQuestionSearch(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('AI 工作台'));
  await _openQuestionSearch(tester);
  await _stageField(tester, '最后读完的章号', '1');
  await _stageField(tester, '检索关键词', '铜铃悬在');
  await _tapActiveTrial(tester, '检索离线正文');
  await _waitQuestionSearch(tester, '可检索 1 / 1 章 · 命中 1 章');
  await _selectQuestionSearchHit(tester, 1);
  await _stageField(tester, _crossInput, _crossQuestion);
  final preview = await _previewWorkbenchQuestionMaterial(tester);
  expect((preview['sources'] as List).single['text'], _firstWorkbenchDraft);
  await _tapActiveTrial(tester, '关闭');
  debugPrintSynchronously(
    'ZP_AI_QUESTION_SEARCH_BRANCH_VERIFIED version=2 adopted=true directions=0',
  );
}

Future<void> _openQuestionSearch(WidgetTester tester) async {
  await _tap(tester, find.text('问答'));
  await _tapActiveTrial(tester, '检索正文问答');
  await _until(tester, () => find.text('检索关键词').evaluate().isNotEmpty);
}

Future<void> _selectQuestionSearchHit(WidgetTester tester, int number) async {
  final hit = find.widgetWithText(
    CheckboxListTile,
    '第 $number 章 · 第 $number 章',
  );
  await _revealStageControl(tester, hit);
  await _tap(tester, find.descendant(of: hit, matching: find.byType(Checkbox)));
  expect(tester.widget<CheckboxListTile>(hit).value, isTrue);
  await _tapActiveTrial(tester, '核对问答范围（已选 1 章）');
  await _until(
    tester,
    () =>
        find.text('本次用途').evaluate().isNotEmpty ||
        find.text('同意此用途').evaluate().isNotEmpty ||
        find.text('准备模型请求').evaluate().isNotEmpty,
  );
  if (find.text('同意此用途').evaluate().isNotEmpty) {
    await _tapActiveTrial(tester, '同意此用途');
  }
  await _tapActiveTrial(tester, '准备模型请求');
  await _until(tester, () => find.text('检索问答').evaluate().length == 1);
}

Future<int> _waitQuestionSearch(WidgetTester tester, String label) async {
  final wait = Stopwatch()..start();
  final result = find.text(label);
  while (result.evaluate().isEmpty &&
      wait.elapsed < const Duration(minutes: 3)) {
    await tester.pump(const Duration(milliseconds: 50));
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  expect(result, findsOneWidget, reason: _visibleTxtLabels(tester));
  return wait.elapsedMilliseconds;
}

Future<Book> _seedSearchCorpus(AppServices services) async {
  final (book, initial) = await _seedBook(services, withWork: false);
  final store = services.books.store;
  final template = (await store.provenText(book, initial.first))!.evidence;
  final chapters = [
    ...initial,
    for (var number = initial.length + 1; number <= _lastNumber; number++)
      BookChapter('第 $number 章', book.uri.resolve('/chapters/$number')),
  ];
  final repeated = '灯光照过树林，远处的船停在那里。' * 85;
  final hit =
      '章首不在检索片段。$repeated$repeated$repeated\n\n'
      '桥下发现$_searchQuote。北门又发现$_searchQuote。';
  await store.saveBook(book, chapters: chapters, favorite: true);
  await store.saveText(book, chapters[2], '$_oldCacheMarker\n$_searchQuote');
  const batchChapters = 128;
  for (var start = 4; start <= _lastNumber; start += batchChapters) {
    await store.db.batch((batch) {
      for (
        var number = start;
        number <= _lastNumber && number < start + batchChapters;
        number++
      ) {
        final chapter = chapters[number - 1];
        final proof = BookDownloadEvidence(
          target: book,
          targetChapter: chapter,
          targetFingerprint: template.targetFingerprint,
          targetEpoch: template.targetEpoch,
          origin: book,
          originChapter: chapter,
          originFingerprint: template.originFingerprint,
          originEpoch: template.originEpoch,
        );
        final body = switch (number) {
          _foundNumber => hit,
          _lastNumber => _lastSearchBody,
          _ => repeated,
        };
        final record = jsonEncode({'body': body, 'evidence': proof.toJson()});
        final hash = sha256.convert(utf8.encode(record)).toString();
        final key = '${book.id}:${chapter.id}';
        batch.customStatement('INSERT INTO app_meta VALUES(?,?)', [
          'books_proven_text_record:$key:$hash',
          record,
        ]);
        batch.customStatement('INSERT INTO app_meta VALUES(?,?)', [
          'books_proven_text_current:$key',
          jsonEncode({'hash': hash}),
        ]);
      }
    });
  }
  return book;
}

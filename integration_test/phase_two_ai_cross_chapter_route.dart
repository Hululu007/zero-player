part of 'phase_two_work_edition_test.dart';

const _crossQuestion = '两章都出现了什么信号？';
const _crossAnswer = '在所引用的章节可以听到铜铃。';
const _crossQuote = '铜铃🙂';
const _crossInput = '关于所选章节的问题';

Future<void> verifyAiCrossChapterQuestion(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-ai-cross-chapter-');
  final sent = <String>[];
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        sent.add(request.jsonBody);
        return chatCompletionFixture(_crossChapterAnswer(2, _crossQuote, 2));
      },
    ),
  );
  final counters = PerformanceCounters.enabled;
  try {
    await _prepareTrialShelf(services);
    final prefix = '灯光照过桥面。${'桥' * 2792}';
    expect(prefix.length, 2799);
    const second = '第 2 章\r\n\r\n桥边响起$_crossQuote。\n\n门边又响起$_crossQuote。';
    final (book, chapters) = await _seedBook(
      services,
      firstBody: '第 1 章\n\n$prefix🙂节选范围以外。',
      secondBody: second,
      thirdBody: '没有勾选的离线正文。',
      fourthBody: '仅旧缓存的正文。',
      withWork: false,
    );
    await services.books.store.deleteText(book, chapters[3]);
    await services.books.store.saveText(book, chapters[3], '仅旧缓存的正文。');
    await _bindWorkbenchTrial(services, false);
    PerformanceCounters.enabled = true;
    int requests() => PerformanceCounters.snapshot()['network.started'] ?? 0;
    final started = requests();
    await _pumpAiWorkbenchShelf(tester, services);
    await _tap(tester, find.text(book.title));
    await _tap(tester, find.widgetWithText(OutlinedButton, 'AI 工作台'));
    await _openCrossChapterPicker(tester);
    expect(find.widgetWithText(CheckboxListTile, '第 4 章'), findsNothing);
    expect(find.widgetWithText(CheckboxListTile, '第 3 章'), findsOneWidget);
    await _tapActiveTrial(tester, '取消');
    expect(sent, isEmpty);
    await _tap(tester, find.byTooltip('AI 工作台'));
    await _openCrossChapterPicker(tester);
    await _stageField(tester, '查找章号或标题', '2');
    await _chooseCrossChapter(tester, 2);
    expect(sent, isEmpty);
    await _stageField(tester, _crossInput, _crossQuestion);
    final draft = await _previewWorkbenchQuestionMaterial(tester);
    expect(draft['sources'], [
      {'chapter': 1, 'title': '第 1 章', 'text': prefix, 'excerpt': true},
      {'chapter': 2, 'title': '第 2 章', 'text': second.split('\r\n\r\n').last},
    ]);
    expect(draft.containsKey('history'), isFalse);
    await _tapActiveTrial(tester, '确认执行一次');
    await _visitCrossChapterCitation(
      tester,
      _crossQuote,
      secondOccurrence: true,
    );
    expect(_viewport(tester)!.text, startsWith('第 2 章\n\n'));
    await _tapActiveTrial(tester, '返回问答');
    await _until(
      tester,
      () =>
          find
              .widgetWithText(TextField, _crossInput)
              .hitTestable()
              .evaluate()
              .length ==
          1,
      failure: () =>
          'The cross-chapter conversation did not reopen. ${_trialDialogState(tester)}',
    );
    await _until(tester, () => find.text(_crossAnswer).evaluate().isNotEmpty);
    expect(find.text(_crossQuestion), findsOneWidget);
    expect(_workbenchQuestionMaterial(sent.single), draft);
    await services.books.store.deleteText(book, chapters.first);
    await _until(tester, () => find.text('跨章问答').evaluate().isEmpty);
    expect(find.text(_crossAnswer), findsNothing);
    expect(sent, hasLength(1));
    expect(requests(), started);
    debugPrintSynchronously(
      'ZP_AI_CROSS_CHAPTER_VERIFIED originals=2 exactOccurrence=2 offline=true returned=true invalidated=true',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    PerformanceCounters.enabled = counters;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _verifyAdoptedCrossChapterQuestion(WidgetTester tester) async {
  await _tap(tester, find.byTooltip('AI 工作台'));
  await _openCrossChapterPicker(tester);
  await _chooseCrossChapter(tester, 1);
  await _stageField(tester, _crossInput, _crossQuestion);
  final materials = await _previewWorkbenchQuestionMaterial(tester);
  expect((materials['sources'] as List).map((row) => row['text']), [
    _firstWorkbenchDraft,
    _secondWorkbenchDraft,
  ]);
  await _tapActiveTrial(tester, '确认执行一次');
  await _visitCrossChapterCitation(tester, '铜铃悬在石桥下。');
  final reader = tester.widget<BookReaderPage>(
    find.byType(BookReaderPage).hitTestable(),
  );
  expect(reader.workReading!.label, endsWith('版本 2'));
  expect(_viewport(tester)!.text, contains(_firstWorkbenchDraft));
  debugPrintSynchronously(
    'ZP_AI_CROSS_CHAPTER_BRANCH_VERIFIED version=2 chapters=2',
  );
}

String _crossChapterAnswer(int chapter, String quote, int occurrence) =>
    citedQuestionFixture([
      {
        'kind': 'source',
        'text': _crossAnswer,
        'chapter': chapter,
        'quote': quote,
        'occurrence': occurrence,
      },
    ]);

Future<void> _openCrossChapterPicker(WidgetTester tester) async {
  await _tap(tester, find.text('问答'));
  await _tapActiveTrial(tester, '跨章问答');
  await _until(tester, () => find.text('选择问答章节').evaluate().isNotEmpty);
}

Future<void> _chooseCrossChapter(WidgetTester tester, int number) async {
  await _tap(tester, find.widgetWithText(CheckboxListTile, '第 $number 章'));
  await _tapActiveTrial(tester, '核对问答范围');
  await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
  await _until(
    tester,
    () =>
        find
            .widgetWithText(TextField, _crossInput)
            .hitTestable()
            .evaluate()
            .length ==
        1,
  );
}

Future<void> _visitCrossChapterCitation(
  WidgetTester tester,
  String quote, {
  bool secondOccurrence = false,
}) async {
  await _tap(tester, await _revealStageControl(tester, find.text('查看原文出处')));
  await _until(tester, () {
    final display = _viewport(tester);
    if (display == null) return false;
    final first = display.text.indexOf(quote);
    final last = display.text.lastIndexOf(quote);
    return last >= 0 &&
        (!secondOccurrence || last > first) &&
        display.highlight == TextRange(start: last, end: last + quote.length);
  });
}

part of 'phase_two_work_edition_test.dart';

const _longBranchName = '万章收尾分支';
const _longOutlineName = '收尾四章灯号提纲';
const _longFirst = 9997;
const _longInterrupted = 9998;
const _longNext = 9999;
const _longEarlyChange = '第一章保留了旧码头的双灯暗号。';
const _longLastChange = '末章手稿保留了船名和黑色旗帜。';
const _longFutureFact = '第万章才揭示银色信箱。';
const _longStageInstruction = '保留雾港的信号顺序，删去无关的回忆。';
const _longAdoptedStage = '铜灯按次序点亮，送信人已经辨认出木桥的信号。';
const _longFactName = '港口通行牌';
const _longFactBefore = '见到蓝色通行牌才放行';
const _longFactAfter = '见到红色通行牌才放行';
const _longWitness = '北门的阿青生还。河口遇难的是同名船工，送信人误以为死者是守门人。';
const _longRepairBody = '北门的阿青接过红色通行牌，放下吊桥。送信人这才明白，旧讣告上写的是河口的船工。';
const _longRepairSummary = '阿青验过红牌，送信人认清了讣告中的同名船工。';
const _longChapterGoals = {
  _longFirst: '写清守门人在码头接到铜灯🙂。',
  _longInterrupted: '让送信人在木桥认出灯号。',
};
const _exerciseStageHistory = bool.fromEnvironment(
  'PHASE_TWO_STAGE_INDEX_HISTORY',
);
const _exerciseDeepWorkHistory = bool.fromEnvironment(
  'PHASE_TWO_DEEP_WORK_HISTORY',
);
const _exerciseStageRepair = bool.fromEnvironment('PHASE_TWO_STAGE_REPAIR');
const _exerciseWritingProgress = bool.fromEnvironment(
  'PHASE_TWO_WRITING_PROGRESS',
);
const _longLatestBackgroundEdit = deepWorkFirstEdit + deepWorkEditCount - 1;
typedef _LongWritingCall = ({
  int chapter,
  String wire,
  String id,
  CancellationToken token,
});

String _longStageText(int chapter) => switch (chapter) {
  _longFirst => '雾漫过码头。守门人接过铜灯，先点亮靠岸的一盏，再点亮桥头那盏。🙂',
  _longInterrupted => '木桥上，送信人认出了那一前一后的双灯。他想起旧讣告，以为北门的阿青早已不在。',
  _longNext => '北门的阿青接过蓝色通行牌，放下吊桥。送信人这才明白，旧讣告上写的是河口的船工。',
  _ => throw StateError('不在写作范围内的第 $chapter 章'),
};

String _longStageSummary(int chapter) => switch (chapter) {
  _longFirst => '守门人接过铜灯，依次点亮岸灯和桥灯。',
  _longInterrupted => '送信人认出了木桥双灯，仍以为阿青已死。',
  _longNext => '阿青验过蓝牌，送信人认清了讣告中的同名船工。',
  _ => throw StateError('不在写作范围内的第 $chapter 章'),
};

String _longStageReply(int chapter, {bool repair = false}) =>
    chatCompletionFixture(
      jsonEncode({
        'text': repair ? _longRepairBody : _longStageText(chapter),
        'summary': repair ? _longRepairSummary : _longStageSummary(chapter),
        'facts': const [],
        'unresolved': const [],
      }),
    );

AppServices _longWritingApp(
  Directory root,
  List<_LongWritingCall> calls,
  Completer<String> lateReply,
) => AppServices.scoped(
  root,
  AppDatabase(File('${root.path}/writing.sqlite')),
  configuredBookAssistant: BookConfiguredAssistant(
    completeLocally: (request, id, token) async {
      token.check();
      final chapter = workStageFixtureChapter(request.jsonBody);
      calls.add((
        chapter: chapter,
        wire: request.jsonBody,
        id: id,
        token: token,
      ));
      if (chapter == _longInterrupted &&
          calls.where((item) => item.chapter == chapter).length == 1) {
        return lateReply.future;
      }
      final prompt = workStageFixturePrompt(request.jsonBody);
      final newPass = prompt.contains('"content":"$_longFactAfter"');
      return _longStageReply(chapter, repair: chapter == _longNext && newPass);
    },
  ),
);

Future<void> verifyAiLongWriting(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-long-writing-');
  final calls = <_LongWritingCall>[];
  final lateReply = Completer<String>();
  AppServices open() => _longWritingApp(root, calls, lateReply);
  var services = open();
  final enabled = PerformanceCounters.enabled;
  try {
    await _prepareTrialShelf(services);
    final book = await _seedSearchCorpus(services);
    final branch = await _lockLongWritingIdentity(
      services,
      book,
      await _seedLongWritingBranch(services, book),
    );
    if (_exerciseStageHistory) {
      await _seedLongWritingHistory(services, book, branch);
    }
    final target = await bindWorkStageFixture(services);
    PerformanceCounters.enabled = true;
    int network() => PerformanceCounters.snapshot()['network.started'] ?? 0;
    final began = network();
    await _openLongWritingBranch(tester, services, book, branch);
    final timing = await _startLongWriting(tester, calls);
    final task = await _interruptLongWriting(
      tester,
      services,
      book,
      target,
      calls,
      lateReply,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    services = open();
    await _prepareTrialShelf(services);
    await _openLongWritingBranch(tester, services, book, branch);
    await _resumeLongWriting(tester, services, book, branch, task, calls);
    await _advanceLongWriting(tester, calls);
    await _verifyLongWritingImpacts(
      tester,
      services,
      book,
      branch,
      task,
      calls,
    );
    if (_exerciseStageHistory) {
      await _reviewIndexedWritingHistory(tester, services);
    }
    if (_exerciseDeepWorkHistory) {
      await tester.pumpWidget(const SizedBox.shrink());
      await _openLongWritingVersion(tester, services, book, branch.count);
      debugPrintSynchronously(
        'ZP_AI_DEEP_HISTORY_ROUTE_VERIFIED priorEdits=$deepWorkEditCount '
        'historicalVersion=${branch.count} historicalReader=true '
        'firstPreviewMs=${timing.elapsed} firstPreviewQueries=${timing.queries}',
      );
    }
    expect(calls.map((item) => item.chapter), [
      _longFirst,
      _longInterrupted,
      _longInterrupted,
      _longNext,
      if (_exerciseStageRepair) _longNext,
    ]);
    _verifyLongWritingMaterials(calls);
    expect(network(), began);
    debugPrintSynchronously(
      'ZP_AI_STAGE_INSTRUCTIONS_VERIFIED preset=true scoped=true '
      'reopened=true nextStageIndependent=true network=0',
    );
    debugPrintSynchronously(
      'ZP_AI_LONG_WRITING_VERIFIED chapters=10000 first=$_longFirst next=$_longNext '
      'adopted=3 attempts=${calls.length} sameBranch=true reopened=true retryIdentity=true '
      'protectedLast=true manualRange=true network=0 '
      'previewMs=${timing.elapsed} previewQueries=${timing.queries}',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    if (!lateReply.isCompleted) lateReply.complete('');
    PerformanceCounters.enabled = enabled;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<BookWorkBranch> _lockLongWritingIdentity(
  AppServices services,
  Book book,
  BookWorkBranch branch,
) async {
  final chapter = (await services.books.store.entry(book))!.chapters.first;
  final variants = BookChapterVariants(services.books, book, chapter);
  final token = CancellationToken();
  final saved = await variants.saveWorkStoryEntry(
    expected: branch,
    chapterId: chapter.id,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '阿青',
      entity: '北门守卫',
      aliases: ['守门人'],
      property: '身份',
      content: _longWitness,
      checked: true,
    ),
    entryDigest: null,
    token: token,
  );
  final story = await variants.workStory(
    saved.id,
    saved.head!,
    token,
    firstChapterId: chapter.id,
    lastChapterId: chapter.id,
  );
  final person = story.notes
      .singleWhere((n) => n.entry.content == _longWitness)
      .entry;
  return variants.lockWorkStoryEntry(
    expected: saved,
    chapterId: chapter.id,
    id: person.id,
    entryDigest: person.digest,
    locked: true,
    token: token,
  );
}

void _verifyLongWritingMaterials(List<_LongWritingCall> calls) {
  for (final call in calls) {
    final prompt = workStageFixturePrompt(call.wire);
    expect(call.wire, isNot(contains('银色信箱')));
    expect(call.wire, isNot(contains(_longLastChange)));
    if (call.chapter != _longNext) {
      if (_exerciseDeepWorkHistory && _exerciseStageRepair) {
        expect(prompt, isNot(contains(_longWitness)));
      }
      continue;
    }
    expect(prompt, contains('"content":"$_longWitness","locked":true'));
    expect(prompt, contains('"after":"${_longStageText(_longInterrupted)}"'));
    expect(
      prompt,
      contains('"stageSummary":"${_longStageSummary(_longInterrupted)}"'),
    );
    expect(prompt, contains('"summary":"$_longAdoptedStage"'));
    final repair = prompt.contains('"selectedChapters":[$_longNext]');
    expect(prompt, contains(repair ? _longFactAfter : _longFactBefore));
    expect(prompt, isNot(contains(repair ? _longFactBefore : _longFactAfter)));
  }
}

Future<void> _verifyLongWritingImpacts(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookWorkBranch before,
  BookWorkStageTask task,
  List<_LongWritingCall> calls,
) async {
  final adopted = await _verifyLongWritingHistory(services, book, before, task);
  await _verifyLongStageImpactRoute(tester, services, book);
  await _verifyLongStageFactRoute(tester, services, book, adopted);
  if (_exerciseStageRepair) {
    await _verifyLongStageRepairRoute(tester, services, book, adopted, calls);
  }
}

Future<void> _verifyLongStageRepairRoute(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookWorkBranch original,
  List<_LongWritingCall> calls,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  final books = services.books;
  final catalog = (await books.store.entry(book))!.chapters;
  final token = CancellationToken();
  final variants = BookChapterVariants(books, book, catalog.first);
  final current = (await variants.workBranches(token)).single;
  final before = await _readLongRepairEdition(variants, current, token);
  final ready = await before.adoptedChanges(
    [_longFirst, _longInterrupted],
    _longNext,
    token,
  );
  await _openLongWritingVersion(tester, services, book, current.count);
  if (!_exerciseWritingProgress) {
    await _jumpContinuity(tester, _longNext, _longStageText(_longNext));
  }
  await _openLongRepairPlan(tester, original.count);
  await _tapPlannerRow(tester, _longOutlineName);
  expect(find.text('重写第 $_longNext 章').hitTestable(), findsOneWidget);
  await _tapActiveTrial(tester, '取消');
  expect((await variants.workBranches(token)).single, current);
  expect(
    await BookWorkStageTasks(
      books.store,
    ).resumable(book, before.live!, token.check),
    isEmpty,
  );
  expect(calls, hasLength(4));
  await _openLongRepairPlan(tester, original.count);
  await _tapPlannerRow(tester, _longOutlineName);
  await _tapActiveTrial(tester, '下一步核对依赖');
  await _tapActiveTrial(tester, '确认范围与依赖');
  await _tapActiveTrial(tester, '准备模型请求');
  final request = await _stageRequestJson(tester, _longNext);
  final prompt = workStageFixturePrompt(request);
  expect(prompt, contains(_longFactAfter));
  expect(prompt, isNot(contains(_longFactBefore)));
  expect(prompt, contains('"selectedChapters":[$_longNext]'));
  expect(prompt, contains(_longAdoptedStage));
  await _tapActiveTrial(tester, '确认本批生成');
  await _chooseStageDraft(tester, _longNext);
  await _tapActiveTrial(tester, '采用所选章节');
  await _tapActiveTrial(tester, '采用所选并保留待核对');
  await _readLongRepairResult(tester);
  final repaired = (await variants.workBranches(token)).single;
  expect(repaired.id, original.id);
  expect(repaired.count, current.count + 1);
  expect(calls.last.wire, request);
  final after = await _readLongRepairEdition(variants, repaired, token);
  final historical = await _readLongRepairEdition(variants, original, token);
  final target = catalog[_longNext - 1];
  final oldText = await historical.read(target, token);
  final newText = await after.read(target, token);
  expect(oldText.body, _longStageText(_longNext));
  expect(oldText.stageSummary, _longStageSummary(_longNext));
  expect(newText.body, _longRepairBody);
  expect(newText.stageSummary, _longRepairSummary);
  expect(newText.body, oldText.body.replaceFirst('蓝色通行牌', '红色通行牌'));
  expect(newText.body, contains('旧讣告上写的是河口的船工'));
  expect((await after.read(catalog.last, token)).body, _longLastChange);
  for (final n in [_longFirst, _longInterrupted]) {
    final retained = await after.read(catalog[n - 1], token);
    expect(retained.body, _longStageText(n));
    expect(retained.stageSummary, _longStageSummary(n));
  }
  debugPrintSynchronously(
    'ZP_LONG_WRITING_EDITIONS historical=blue current=red retained=2 ending=unchanged',
  );
  expect(
    await after.adoptedChanges(
      [_longFirst, _longInterrupted],
      _longNext,
      token,
    ),
    ready,
  );
  expect(
    after.stageCheckpoint(original.head!, _lastNumber)?.repairChapters,
    isEmpty,
  );
  expect(
    after.stageCheckpoint(repaired.head!, _lastNumber)?.repairs,
    original.head,
  );
  debugPrintSynchronously(
    'ZP_AI_STAGE_REPAIR_VERIFIED affected=$_longNext kept=$_longFirst,$_longInterrupted '
    'request=1 cancel=0 newFact=true sameBranch=true historical=true',
  );
}

Future<void> _readLongRepairResult(WidgetTester tester) async {
  if (_exerciseWritingProgress) {
    await _until(
      tester,
      () =>
          find.text('查阅至第 $_lastNumber 章').hitTestable().evaluate().length == 1,
    );
    expect(find.textContaining('待重审 0').hitTestable(), findsWidgets);
    expect(find.text('待重审阶段').hitTestable(), findsNothing);
    await _tapActiveTrial(tester, '关闭');
    await _jumpContinuity(tester, _longNext, _longRepairBody);
    debugPrintSynchronously(
      'ZP_AI_WRITING_PROGRESS_REPAIR_VERIFIED chapters=$_lastNumber '
      'defaultHidden=true selectedScope=true repaired=$_longNext retainedScope=true pending=0',
    );
  }
  await _until(
    tester,
    () => _viewport(tester)?.text.contains(_longRepairBody) ?? false,
  );
}

Future<BookWorkReading> _readLongRepairEdition(
  BookChapterVariants variants,
  BookWorkBranch branch,
  CancellationToken token,
) async {
  final opened = await variants.openWorkVersion(branch.id, branch.head, token);
  return BookWorkReading.fromWork(
    variants: variants,
    branch: opened.branch,
    revision: opened.revision,
    edition: opened.edition,
  );
}

Future<void> _openLongRepairPlan(WidgetTester tester, int version) async {
  if (_exerciseWritingProgress) {
    await _openAiWritingPlanner(tester);
    await _until(
      tester,
      () => find.text('查阅至第 1 章').hitTestable().evaluate().length == 1,
    );
    expect(find.text('待重审阶段').hitTestable(), findsNothing);
    await _viewLongWritingProgress(tester);
    expect(find.textContaining('待重审 1').hitTestable(), findsWidgets);
    await _tapPlannerRow(tester, '待重审阶段');
  } else {
    final entry = find.byTooltip('AI 工作台');
    await _until(tester, () => entry.hitTestable().evaluate().length == 1);
    await _tap(tester, entry);
    await _tap(tester, find.widgetWithText(Tab, '分支'));
    await _tapPlannerRow(tester, '已采用阶段');
  }
  final row = find.text('第 $_longNext 章 · 版本 $version · 待重审');
  await _tap(tester, await _revealStageControl(tester, row));
  await _tapActiveTrial(tester, '重写受影响章节');
}

Future<void> _verifyLongStageImpactRoute(
  WidgetTester tester,
  AppServices services,
  Book book,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  final (updated, impacted) = await _rewriteLongStageInput(services, book);
  await _openLongWritingBranch(tester, services, book, updated);
  await _openStaleLongStage(tester, impacted);
  expect(find.text('所用阶段汇总需要重审'), findsOneWidget);
  expect(find.text('所用前文第 $_longInterrupted 章的改写已变化'), findsNothing);
  expect(find.text('带入此阶段汇总'), findsNothing);
  await _tapActiveTrial(tester, '关闭');
  debugPrintSynchronously(
    'ZP_AI_STAGE_IMPACT_VERIFIED updated=$_longFirst unchanged=$_longInterrupted '
    'affected=$_longNext history=true staleSelectionBlocked=true',
  );
}

Future<void> _openStaleLongStage(WidgetTester tester, int version) async {
  await _selectLongOutline(tester);
  await _stageField(tester, '生成起始章', '$_lastNumber');
  await _stageField(tester, '生成结束章', '$_lastNumber');
  await _tapActiveTrial(tester, '下一步核对依赖');
  final field = find.widgetWithText(ListTile, '选择阶段汇总');
  await _tap(tester, await _revealStageControl(tester, field));
  final row = find.text('第 $_longNext 章 · 版本 $version · 待重审');
  await _tap(tester, await _revealStageControl(tester, row));
  final historical = find.byWidgetPredicate(
    (widget) =>
        widget is SelectableText &&
        widget.data?.endsWith(_longStageSummary(_longNext)) == true,
  );
  await _until(tester, () => historical.evaluate().isNotEmpty);
}

Future<void> _verifyLongStageFactRoute(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookWorkBranch adopted,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  final books = services.books;
  final chapters = (await books.store.entry(book))!.chapters;
  final token = CancellationToken();
  final variants = BookChapterVariants(books, book, chapters.first);
  final current = (await variants.workBranches(token)).single;
  final rolled = await variants.rollbackWorkBranch(
    expected: current,
    revision: adopted.head!,
    token: token,
  );
  await _openLongWritingVersion(tester, services, book, rolled.count);
  await _editLongStageFact(tester);
  final updated = (await variants.workBranches(token)).single;
  expect(updated.count, rolled.count + 1);
  final chosen = await variants.openWorkVersion(
    updated.id,
    updated.head,
    token,
  );
  final reading = BookWorkReading.fromWork(
    variants: variants,
    branch: chosen.branch,
    revision: chosen.revision,
    edition: chosen.edition,
  );
  expect((await reading.read(chapters.first, token)).body, _longEarlyChange);
  expect(
    (await reading.read(chapters[_longNext - 1], token)).body,
    _longStageText(_longNext),
  );
  final stage = reading.stageCheckpoint(adopted.head!, _lastNumber)!;
  expect(stage.changedMembers, isFalse);
  expect(stage.changedEarlierChapters, isFalse);
  expect(stage.factChanges.single.targets, [_longNext]);
  await _openAiWritingPlanner(tester);
  await _openStaleLongStage(tester, adopted.count);
  expect(find.text('所用设定已变化'), findsOneWidget);
  final fact = find.widgetWithText(ListTile, '第 1 章 · $_longFactName · 灯号');
  await _tap(tester, await _revealStageControl(tester, fact));
  await _until(tester, () => find.text('对照阶段所用设定').evaluate().length == 1);
  for (final text in [_longFactBefore, _longFactAfter]) {
    expect(
      find.byWidgetPredicate(
        (widget) => widget is SelectableText && widget.data == text,
      ),
      findsOneWidget,
    );
  }
  await _tapActiveTrial(tester, '关闭对照');
  expect(find.text('带入此阶段汇总'), findsNothing);
  await _tapActiveTrial(tester, '关闭');
  debugPrintSynchronously(
    'ZP_AI_STAGE_FACTS_VERIFIED factChapter=1 affected=$_longNext '
    'editOnly=true compare=true staleSelectionBlocked=true',
  );
}

Future<void> _editLongStageFact(WidgetTester tester) async {
  await _openContinuityReport(tester);
  final item = find.widgetWithText(ListTile, '$_longFactName · 灯号');
  await _revealContinuityNote(tester, item);
  await _tap(tester, item);
  await _stageField(tester, '设定内容', _longFactAfter);
  final checked = find.widgetWithText(CheckboxListTile, '已核对当前修订');
  await _revealStageControl(tester, checked);
  if (tester.widget<CheckboxListTile>(checked).value != true) {
    await _tap(tester, checked);
  }
  await _tapActiveTrial(tester, '保存');
  await _until(
    tester,
    () => find.text('查阅所选章节').hitTestable().evaluate().isEmpty,
  );
  await tester.pumpAndSettle();
}

Future<(BookWorkBranch, int)> _rewriteLongStageInput(
  AppServices services,
  Book book,
) async {
  final books = services.books;
  final chapters = (await books.store.entry(book))!.chapters;
  final input = chapters[_longFirst - 1];
  final token = CancellationToken();
  final variants = BookChapterVariants(books, book, input);
  final branch = (await variants.workBranches(token)).single;
  final version = await variants.openWorkVersion(branch.id, branch.head, token);
  final reading = BookWorkReading.fromWork(
    variants: variants,
    branch: version.branch,
    revision: version.revision,
    edition: version.edition,
  );
  final before = (await reading.read(input, token)).body;
  final updated = await variants.adoptWorkDraft(
    branchId: branch.id,
    edition: branch.head!,
    anchor: workDraftChapter(
      book.id,
      input.id,
      reading.scope,
      before,
    ).anchor(input.id, 0, before.length),
    draft: '守门人取消了原先约定的第一盏灯。',
    token: token,
  );
  final head = await variants.openWorkVersion(updated.id, updated.head, token);
  final updatedReading = BookWorkReading.fromWork(
    variants: variants,
    branch: head.branch,
    revision: head.revision,
    edition: head.edition,
  );
  expect(
    updatedReading.stageInputsChangedForChapter(chapters[_longNext - 1]),
    isTrue,
  );
  expect(
    (await updatedReading.read(chapters[_longNext - 1], token)).body,
    _longStageText(_longNext),
  );
  return (updated, branch.count);
}

Future<void> _seedLongWritingHistory(
  AppServices services,
  Book book,
  BookWorkBranch branch,
) async {
  final store = services.books.store;
  final outlineChapter = (await store.entry(book))!.chapters.first.id;
  await store.writeBookValue(
    book,
    BookWorkStageTasks.storageKey(book),
    stageHistoryFixture(branch: branch.id, outlineChapter: outlineChapter),
  );
}

Future<BookWorkBranch> _seedLongWritingBranch(
  AppServices services,
  Book book,
) async {
  final books = services.books;
  final chapters = (await books.store.entry(book))!.chapters;
  expect(chapters, hasLength(_lastNumber));
  final token = CancellationToken();
  final snapshots = BookReadingSnapshotReader(books);
  final first = BookChapterVariants(books, book, chapters.first);
  final source = await snapshots.readLocal(book, first.chapter, token);
  final beginning = await first.adoptOriginalWorkDraft(
    anchor: source.chapterAnchor(0, source.body.length),
    draft: _longEarlyChange,
    name: _longBranchName,
    token: token,
  );
  final earlier = _exerciseDeepWorkHistory
      ? await appendDeepWorkEdits(
          first,
          beginning,
          chapters,
          token,
          first: deepWorkFirstEdit,
          last: _longLatestBackgroundEdit,
        )
      : beginning;
  final last = BookChapterVariants(books, book, chapters.last);
  final ending = await snapshots.readLocal(book, last.chapter, token);
  final endingBranch = await last.adoptWorkDraft(
    branchId: earlier.id,
    edition: earlier.head!,
    anchor: workDraftChapter(
      book.id,
      last.chapter.id,
      liveWorkReadingScope(earlier.id, earlier.head!),
      ending.body,
    ).anchor(last.chapter.id, 0, ending.body.length),
    draft: _longLastChange,
    token: token,
  );
  final future = await last.saveWorkStoryEntry(
    expected: endingBranch,
    chapterId: last.chapter.id,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '银色信箱',
      property: '出现',
      content: _longFutureFact,
      activeChapters: (first: _lastNumber, last: _lastNumber),
      checked: true,
    ),
    entryDigest: null,
    token: token,
  );
  final outlined = await first.saveWorkStoryEntry(
    expected: future,
    chapterId: first.chapter.id,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.outline,
      subject: _longOutlineName,
      content: '在码头传递暗号，通过灯号变化衔接已经保存的末章。',
      activeChapters: (first: _longFirst, last: _lastNumber),
    ),
    entryDigest: null,
    token: token,
  );
  return first.saveWorkStoryEntry(
    expected: outlined,
    chapterId: first.chapter.id,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: _longFactName,
      property: '灯号',
      content: _longFactBefore,
      activeChapters: (first: 1, last: null),
      checked: true,
    ),
    entryDigest: null,
    token: token,
  );
}

Future<void> _openLongWritingBranch(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookWorkBranch branch,
) async {
  await _openLongWritingVersion(tester, services, book, branch.count);
  await _openAiWritingPlanner(tester);
}

Future<void> _openLongWritingVersion(
  WidgetTester tester,
  AppServices services,
  Book book,
  int number,
) async {
  await _pumpAiWorkbenchShelf(tester, services);
  await _tap(tester, find.text(book.title));
  await _tapActiveTrial(tester, '阅读分支');
  await _tap(tester, find.widgetWithText(ListTile, _longBranchName));
  await _tap(tester, find.widgetWithText(ListTile, '版本 $number'));
  await _until(
    tester,
    () => find.text('$_longBranchName · 版本 $number').evaluate().length == 1,
  );
  await _tapActiveTrial(tester, '阅读此版本');
  await _until(
    tester,
    () => _viewport(tester)?.text.contains(_longEarlyChange) ?? false,
  );
}

Future<void> _selectLongOutline(WidgetTester tester) async {
  if (_exerciseWritingProgress) {
    await _viewLongWritingProgress(tester);
    final outline = find.widgetWithText(ListTile, _longOutlineName);
    await _tap(tester, await _revealStageControl(tester, outline));
  } else {
    await _stageField(tester, '查阅提纲至第几章', '$_longFirst');
    await _tapActiveTrial(tester, '查阅');
    await _tapPlannerRow(tester, _longOutlineName);
  }
}

Future<void> _viewLongWritingProgress(WidgetTester tester) async {
  final entire = find.text('查阅至第 $_lastNumber 章').hitTestable();
  final showAll = find.widgetWithText(TextButton, '查到书末').hitTestable();
  await _until(
    tester,
    () => entire.evaluate().isNotEmpty || showAll.evaluate().isNotEmpty,
    failure: () => _trialDialogState(tester),
  );
  if (entire.evaluate().isEmpty) {
    await _tapActiveTrial(tester, '查到书末');
  }
  await _until(
    tester,
    () => entire.evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
}

Future<void> _verifyInitialWritingProgress(WidgetTester tester) async {
  expect(find.text('查阅至第 1 章').hitTestable(), findsOneWidget);
  expect(find.text(_longOutlineName), findsNothing);
  final timer = Stopwatch()..start();
  final before = PerformanceCounters.snapshot()['db.queries'] ?? 0;
  await _viewLongWritingProgress(tester);
  final next = find.textContaining('续写第 $_longFirst–$_longNext 章');
  await _until(tester, () => next.evaluate().length == 1);
  timer.stop();
  final queries = (PerformanceCounters.snapshot()['db.queries'] ?? 0) - before;
  debugPrintSynchronously(
    'ZP_AI_WRITING_PROGRESS_VERIFIED chapters=$_lastNumber '
    'initial=1 next=$_longFirst-$_longNext durationMs=${timer.elapsedMilliseconds} queries=$queries',
  );
}

Future<({int elapsed, int queries})> _startLongWriting(
  WidgetTester tester,
  List<_LongWritingCall> calls,
) async {
  final timer = Stopwatch()..start();
  int queries() => PerformanceCounters.snapshot()['db.queries'] ?? 0;
  final began = queries();
  await _until(tester, () => find.text('此范围没有已保存的提纲或任务').evaluate().isNotEmpty);
  expect(find.text(_longOutlineName), findsNothing);
  if (_exerciseWritingProgress) await _verifyInitialWritingProgress(tester);
  await _selectLongOutline(tester);
  expect(_plannerField(tester, '生成起始章'), '$_longFirst');
  expect(_plannerField(tester, '生成结束章'), '$_longNext');
  await _stageField(tester, '生成结束章', '$_longInterrupted');
  if (_exerciseDeepWorkHistory) {
    await _stageField(tester, '查阅设定起始章', _exerciseStageRepair ? '2' : '1');
  }
  await _stageField(tester, '本次请求次数上限', '3');
  await _setLongWritingInstructions(tester);
  await _tapActiveTrial(tester, '下一步核对依赖');
  await _setLongWritingChapterGoals(tester);
  await _tapActiveTrial(tester, '确认范围与依赖');
  await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
  final first = await _stageRequestJson(tester, _longFirst);
  timer.stop();
  final count = queries() - began;
  final prompt = workStageFixturePrompt(first);
  expect(
    prompt,
    contains(
      _exerciseDeepWorkHistory
          ? deepWorkDraft(_longLatestBackgroundEdit)
          : _longEarlyChange,
    ),
  );
  expect(prompt, isNot(contains(_longLastChange)));
  expect(prompt, isNot(contains(_longFutureFact)));
  expect(prompt, contains(BookRewriteWorkflow.polish.instruction));
  expect(prompt, contains(_longStageInstruction));
  expect(prompt, contains(_longChapterGoals[_longFirst]));
  expect(prompt, isNot(contains(_longChapterGoals[_longInterrupted])));
  expect(find.text('第 $_longInterrupted 章的完整请求'), findsNothing);
  expect(calls, isEmpty);
  await _tapActiveTrial(tester, '确认本批生成');
  await _until(
    tester,
    () => calls.length == 1,
    failure: () => _trialDialogState(tester),
  );
  await _until(
    tester,
    () => find.text('准备下一批请求').hitTestable().evaluate().length == 1,
  );
  expect(calls.single.wire, first);
  return (elapsed: timer.elapsedMilliseconds, queries: count);
}

Future<void> _setLongWritingInstructions(WidgetTester tester) async {
  final field = find.widgetWithText(
    DropdownButtonFormField<BookRewriteWorkflow>,
    '阶段改写工作流',
  );
  await _tap(tester, await _revealStageControl(tester, field));
  await _tap(tester, find.text(BookRewriteWorkflow.polish.label));
  const label = '直接描述本阶段怎么改';
  final preset = BookRewriteWorkflow.polish.instruction;
  expect(_plannerField(tester, label), preset);
  await _stageField(tester, label, '$preset\n$_longStageInstruction');
}

Future<void> _setLongWritingChapterGoals(WidgetTester tester) async {
  final toggle = find.text('逐章写作目标');
  await _tap(tester, await _revealStageControl(tester, toggle));
  for (final entry in _longChapterGoals.entries) {
    await _stageField(tester, '第 ${entry.key} 章写作目标', entry.value);
  }
}

Future<BookWorkStageTask> _interruptLongWriting(
  WidgetTester tester,
  AppServices services,
  Book book,
  ExternalSharingTarget target,
  List<_LongWritingCall> calls,
  Completer<String> lateReply,
) async {
  await _tapActiveTrial(tester, '准备下一批请求');
  final second = await _stageRequestJson(tester, _longInterrupted);
  final prompt = workStageFixturePrompt(second);
  expect(prompt, contains(_longStageSummary(_longFirst)));
  expect(prompt, contains(_longStageInstruction));
  expect(prompt, contains(_longChapterGoals[_longInterrupted]));
  expect(prompt, isNot(contains(_longChapterGoals[_longFirst])));
  await _tapActiveTrial(tester, '确认本批生成');
  await _until(tester, () => calls.length == 2);
  expect(calls.last.wire, second);
  await services.externalSharingPolicy.setConsent(target, false);
  await _until(
    tester,
    () =>
        calls.last.token.isCancelled &&
        find.text('阶段稿准备与核对').hitTestable().evaluate().isEmpty,
  );
  lateReply.complete(_longStageReply(_longInterrupted));
  await tester.pump();
  final saved = (await BookWorkStageTasks(services.books.store).list(
    book,
    () {},
  )).singleWhere((item) => item.scope.range.last == _longInterrupted);
  expect(saved.completed, {_longFirst});
  expect(saved.usedCalls, 2);
  expect(saved.adopted, isNull);
  return saved;
}

Future<void> _resumeLongWriting(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookWorkBranch branch,
  BookWorkStageTask checkpoint,
  List<_LongWritingCall> calls,
) async {
  final store = BookWorkStageTasks(services.books.store);
  final restored = await store.read(book, checkpoint.id, () {});
  expect(restored.completed, checkpoint.completed);
  expect(restored.usedCalls, checkpoint.usedCalls);
  if (_exerciseWritingProgress) expect(restored.browseThrough, _lastNumber);
  expect(restored.scope.instructions.stage, endsWith(_longStageInstruction));
  expect(restored.scope.instructions.chapters, _longChapterGoals);
  await _tapPlannerRow(tester, '继续第 $_longFirst–$_longInterrupted 章任务');
  await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
  final instructions = find.text('查看已保存的写作要求');
  await _tap(tester, await _revealStageControl(tester, instructions));
  expect(
    find.byWidgetPredicate(
      (widget) =>
          widget is SelectableText &&
          widget.data == _longChapterGoals[_longInterrupted],
    ),
    findsOneWidget,
  );
  await _tap(tester, await _revealStageControl(tester, instructions));
  final retried = await _stageRequestJson(tester, _longInterrupted);
  final interrupted = calls.last;
  expect(retried, interrupted.wire);
  expect(find.text('第 $_longFirst 章的完整请求'), findsNothing);
  await _acceptLongWritingDrafts(tester, [
    _longFirst,
    _longInterrupted,
  ], summary: _longAdoptedStage);
  expect(calls.last.id, interrupted.id);
  expect(calls.last.wire, interrupted.wire);
  final done = await store.read(book, checkpoint.id, () {});
  expect(done.completed, {_longFirst, _longInterrupted});
  expect(done.usedCalls, 3);
  expect(done.adopted?.branch, branch.id);
}

Future<void> _acceptLongWritingDrafts(
  WidgetTester tester,
  List<int> chapters, {
  String? summary,
}) async {
  await _tapActiveTrial(tester, '确认本批生成');
  for (final chapter in chapters) {
    await _chooseStageDraft(tester, chapter);
  }
  await _tapActiveTrial(tester, '采用所选章节');
  if (summary != null) {
    await _stageField(tester, '阶段汇总', summary);
  }
  await _tapActiveTrial(tester, '采用所选并保留待核对');
  await _until(
    tester,
    () => find.text('AI 生成提纲').hitTestable().evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
}

Future<void> _advanceLongWriting(
  WidgetTester tester,
  List<_LongWritingCall> calls,
) async {
  if (_exerciseWritingProgress) {
    await _until(
      tester,
      () =>
          find.text('查阅至第 $_lastNumber 章').hitTestable().evaluate().length == 1,
    );
    expect(find.textContaining('续写第 $_longNext 章'), findsOneWidget);
  }
  await _selectLongOutline(tester);
  expect(_plannerField(tester, '生成起始章'), '$_longNext');
  expect(_plannerField(tester, '生成结束章'), '$_longNext');
  await _stageField(tester, '查阅设定起始章', '1');
  await _tapActiveTrial(tester, '下一步核对依赖');
  await _reviewLongWritingSummary(tester);
  await _selectLongStageCheckpoint(tester);
  await _tapActiveTrial(tester, '确认范围与依赖');
  await _tapActiveTrial(tester, '准备模型请求');
  final next = await _stageRequestJson(tester, _longNext);
  final prompt = workStageFixturePrompt(next);
  expect(prompt, contains(_longStageText(_longInterrupted)));
  expect(
    prompt,
    contains('"stageSummary":"${_longStageSummary(_longInterrupted)}"'),
  );
  expect(prompt, isNot(contains(_longStageSummary(_longFirst))));
  expect(prompt, contains('"previousStage":'));
  expect(prompt, contains('"chapters":[$_longFirst,$_longInterrupted]'));
  expect(prompt, contains(_longAdoptedStage));
  expect(prompt, contains(_longFactBefore));
  expect(prompt, isNot(contains(_longEarlyChange)));
  expect(prompt, isNot(contains(_longLastChange)));
  expect(prompt, isNot(contains(_longFutureFact)));
  expect(prompt, isNot(contains(_longStageInstruction)));
  expect(prompt, isNot(contains(_longChapterGoals[_longInterrupted])));
  await _acceptLongWritingDrafts(tester, [_longNext]);
  expect(calls.last.wire, next);
  await _selectLongOutline(tester);
  expect(find.text('此范围没有可续写的未采用章。如需重写，请填写起止章。'), findsOneWidget);
  expect(_plannerField(tester, '生成起始章'), isEmpty);
  expect(_plannerField(tester, '生成结束章'), isEmpty);
  await _stageField(tester, '生成起始章', '$_lastNumber');
  await _stageField(tester, '生成结束章', '$_lastNumber');
  await _tapActiveTrial(tester, '下一步核对依赖');
  expect(find.text('确认范围与依赖').hitTestable(), findsOneWidget);
}

Future<void> _selectLongStageCheckpoint(WidgetTester tester) async {
  final field = find.widgetWithText(ListTile, '选择阶段汇总');
  await _tap(tester, await _revealStageControl(tester, field));
  final row = find.widgetWithText(ListTile, _longOutlineName);
  await _tap(tester, await _revealStageControl(tester, row));
  final summary = find.byWidgetPredicate(
    (widget) => widget is SelectableText && widget.data == _longAdoptedStage,
  );
  await _until(tester, () => summary.evaluate().isNotEmpty);
  await _tapActiveTrial(tester, '带入此阶段汇总');
}

Future<void> _reviewLongWritingSummary(WidgetTester tester) async {
  final field = find.widgetWithText(ListTile, '选择已采用的前文改写');
  await _tap(tester, await _revealStageControl(tester, field));
  final preview = find.byTooltip('查看第 $_longInterrupted 章的变更');
  await _tap(tester, await _revealStageControl(tester, preview));
  final summary = find.byWidgetPredicate(
    (widget) =>
        widget is SelectableText &&
        widget.data == _longStageSummary(_longInterrupted),
  );
  await _until(tester, () => summary.evaluate().isNotEmpty);
  expect(find.text('采用稿摘要'), findsOneWidget);
  await _tapActiveTrial(tester, '确认前文变更');
}

Future<BookWorkBranch> _verifyLongWritingHistory(
  AppServices services,
  Book book,
  BookWorkBranch before,
  BookWorkStageTask checkpoint,
) async {
  final books = services.books;
  final chapters = (await books.store.entry(book))!.chapters;
  final token = CancellationToken();
  final variants = BookChapterVariants(books, book, chapters.first);
  final branch = (await variants.workBranches(token)).single;
  expect(branch.id, before.id);
  expect(branch.count, before.count + 3);
  final version = await variants.openWorkVersion(branch.id, branch.head, token);
  final reading = BookWorkReading.fromWork(
    variants: variants,
    branch: version.branch,
    revision: version.revision,
    edition: version.edition,
  );
  for (final number in [_longFirst, _longInterrupted, _longNext]) {
    final written = await reading.read(chapters[number - 1], token);
    expect(written.body, _longStageText(number));
    expect(written.stageSummary, _longStageSummary(number));
  }
  expect((await reading.read(chapters.last, token)).body, _longLastChange);
  final original = await BookReadingSnapshotReader(
    books,
  ).readLocal(book, chapters.last, token);
  expect(original.body, _lastSearchBody);
  final jobs = await BookWorkStageTasks(books.store).list(book, () {});
  expect(
    jobs,
    hasLength(_exerciseStageHistory ? stageHistoryGroupCount + 2 : 2),
  );
  if (_exerciseStageHistory) {
    final first = jobs.singleWhere((item) => item.id == stageHistoryTaskId(0));
    expect(first.completed.length, 12);
    expect(first.adopted?.branch, before.id);
    final pending = jobs.singleWhere(
      (item) => item.id == stageHistoryTaskId(stageHistoryGroupCount - 1),
    );
    expect(pending.usedCalls, 0);
    expect(pending.completed, isEmpty);
  }
  final thisOutline = jobs.where(
    (item) => item.outlineId == checkpoint.outlineId,
  );
  expect(thisOutline, hasLength(2));
  final next = thisOutline.singleWhere((item) => item.id != checkpoint.id);
  final firstStage = thisOutline.singleWhere(
    (item) => item.id == checkpoint.id,
  );
  final source = firstStage.adopted!.revision;
  expect(next.scope.adoptedChapters, [_longInterrupted]);
  expect(next.scope.previousStage, source);
  expect(next.completed, {_longNext});
  expect(next.usedCalls, 1);
  expect(next.adopted, (branch: branch.id, revision: branch.head!));
  expect(reading.stageCheckpointsBefore(_longInterrupted), isEmpty);
  final material = await reading.readStageCheckpoint(source, _longNext, token);
  expect(material.chapters, [_longFirst, _longInterrupted]);
  expect(material.summary, _longAdoptedStage);
  debugPrintSynchronously(
    'ZP_AI_STAGE_CHECKPOINT_VERIFIED first=$_longFirst last=$_longInterrupted '
    'target=$_longNext edited=true preview=true frozen=true',
  );
  debugPrintSynchronously(
    'ZP_AI_ADOPTED_SUMMARY_VERIFIED source=$_longInterrupted target=$_longNext '
    'picker=true request=true currentRevision=true',
  );
  return branch;
}

Future<void> _reviewIndexedWritingHistory(
  WidgetTester tester,
  AppServices services,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await _openDownloadsStageTab(tester, services);
  await _tap(
    tester,
    find.widgetWithText(
      ListTile,
      '阶段写作 · 第 $_longFirst–$_longInterrupted 章 · 已采用',
    ),
  );
  await _tapActiveTrial(tester, '准备模型请求');
  final summary = await _revealStageControl(
    tester,
    find.text(_longStageSummary(_longInterrupted)),
  );
  expect(summary.hitTestable(), findsOneWidget);
  expect(find.text('任务已采用，可回看保留的稿件。'), findsOneWidget);
  await _tapActiveTrial(tester, '关闭');
  debugPrintSynchronously(
    'ZP_AI_STAGE_HISTORY_VERIFIED legacy=$stageHistoryGroupCount '
    'total=${stageHistoryGroupCount + (_exerciseStageRepair ? 3 : 2)} cachedAdopted=true',
  );
}

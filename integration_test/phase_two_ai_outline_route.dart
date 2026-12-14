part of 'phase_two_work_edition_test.dart';

const _outlineGoal = '安排乙带着旧钥匙回到码头，查清祖传印信的来历。';
const _outlineTemplate = '用简短的行动描述说明章节承接。';
const _outlineName = '新稿回到码头';
const _editedOutlineName = '读者校订的码头提纲';
const _outlineIssue = '旧钥匙是否真能开启仓门待核对。';
const _outlineScopedFact = '第三章只从侧门进入';
const _outlineFutureFact = '第四章船上藏有信筒';
const _editedOutlineText = '第 2 章 乙先藏起钥匙。\n第 3 章 两人用旧信确认印信来历。';
const _editedOutlineSummary = '乙把铜钥匙藏在码头，暂未与陌生人交接。';

Future<void> verifyAiGeneratedOutline(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-ai-outline-');
  final requests = <String>[];
  final database = File('${root.path}/outline.sqlite');
  AppServices open() => AppServices.scoped(
    root,
    AppDatabase(database),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        requests.add(request.jsonBody);
        final prompt = workStageFixturePrompt(request.jsonBody);
        return chatCompletionFixture(
          prompt.contains('"outlineRange"')
              ? _outlineFixtureReply()
              : BookWorkStageFixture.reply(
                  workStageFixtureChapter(request.jsonBody),
                ),
        );
      },
    ),
  );
  var services = open();
  final counters = PerformanceCounters.enabled;
  try {
    await _prepareTrialShelf(services);
    final fixture = await _seedOutlineFacts(services);
    await bindWorkStageFixture(services);
    await _seedOutlineTemplate(services, fixture.work.book);
    await _openContinuityBranch(tester, fixture.work, branch: fixture.branch);
    PerformanceCounters.enabled = true;
    final network = PerformanceCounters.snapshot()['network.started'] ?? 0;
    final exact = await _previewGeneratedOutline(tester, consent: true);
    _verifyOutlineWire(exact);
    await _tapActiveTrial(tester, '关闭');
    expect(requests, isEmpty);
    await _expectNoOutlineSaved(fixture);

    expect(await _previewGeneratedOutline(tester), exact);
    await _tapActiveTrial(tester, '确认执行一次');
    await _openOutlineEditor(tester);
    await _tapActiveTrial(tester, '取消');
    expect(requests, [exact]);
    await _expectNoOutlineSaved(fixture);

    expect(await _previewGeneratedOutline(tester), exact);
    await _tapActiveTrial(tester, '读取已保存结果');
    await _openOutlineEditor(tester);
    await _stageField(tester, '提纲名称', _editedOutlineName);
    await _stageField(tester, '提纲内容', _editedOutlineText);
    await _tapActiveTrial(tester, '保存');
    await _until(
      tester,
      () =>
          find
              .widgetWithText(ListTile, _editedOutlineName)
              .hitTestable()
              .evaluate()
              .length ==
          1,
      failure: () => _trialDialogState(tester),
    );
    await _tapPlannerRow(tester, _editedOutlineName);
    final outlineId = await _verifySavedGeneratedOutline(fixture);
    final stage = await _writeFromGeneratedOutline(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    services = open();
    await _prepareTrialShelf(services);
    await _verifyReopenedOutlineAdoption(services, fixture, outlineId);
    expect(requests, [exact, stage]);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, network);
    debugPrintSynchronously(
      'ZP_AI_STAGE_OUTLINE_VERIFIED range=2,3 generated=1 '
      'cacheReplay=0 stage=1 canceled=0 sameBranch=true adopted=2 reopened=true network=0',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    PerformanceCounters.enabled = counters;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<BookWorkStageFixture> _seedOutlineFacts(AppServices services) async {
  final seeded = await BookWorkStageFixture.seed(services);
  final work = seeded.work;
  final versions = work.variants(3);
  var branch = seeded.branch;
  for (final (chapter, content) in [
    (3, _outlineScopedFact),
    (4, _outlineFutureFact),
  ]) {
    branch = await versions.saveWorkStoryEntry(
      expected: branch,
      chapterId: versions.chapter.id,
      entry: BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '仓门',
        property: '进入方式',
        content: content,
        activeChapters: (first: chapter, last: chapter),
        checked: true,
      ),
      entryDigest: null,
      token: work.token,
    );
  }
  return BookWorkStageFixture(work, branch, seeded.outline);
}

Future<void> _seedOutlineTemplate(AppServices services, Book book) async {
  const purpose = BookAssistantPurpose.stageOutline;
  final templates = BookPromptTemplates.forBook(services.books.store, book);
  await templates.save(
    template: BookPromptTemplate(
      name: '阶段提纲夹具模板',
      purpose: purpose,
      placement: BookPromptPlacement.append,
      instructions: _outlineTemplate,
    ),
    previous: await templates.load(purpose, () {}),
    check: () {},
  );
}

String _outlineFixtureReply() => jsonEncode({
  'title': _outlineName,
  'chapters': [
    {'chapter': 2, 'plan': '乙带着旧钥匙回到码头。'},
    {'chapter': 3, 'plan': '甲和乙对照遗嘱，核实交接。'},
  ],
  'unresolved': [_outlineIssue],
});

Future<String> _previewGeneratedOutline(
  WidgetTester tester, {
  bool consent = false,
}) async {
  await _openAiWritingPlanner(tester);
  await _tapActiveTrial(tester, 'AI 生成提纲');
  expect(_plannerField(tester, '提纲起始章'), '1');
  expect(_plannerField(tester, '提纲结束章'), '1');
  await _stageField(tester, '提纲起始章', '2');
  await _stageField(tester, '提纲结束章', '3');
  await _stageField(tester, '查阅设定起始章（可选）', '1');
  final earlier = find.widgetWithText(ListTile, '选择已采用的前文改写');
  await _tap(tester, await _revealStageControl(tester, earlier));
  await _tap(tester, find.widgetWithText(CheckboxListTile, '带入第 1 章的改写'));
  await _tapActiveTrial(tester, '确认前文变更');
  await _stageField(tester, '描述这段情节要怎样发展', _outlineGoal);
  await _tapActiveTrial(tester, '核对提纲材料');
  if (consent) await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
  await _tapActiveTrial(tester, '预览请求');
  return _visibleConfiguredTrialJson(
    tester,
    endpoint: 'https://work-stage-fixture.example/v1/chat/completions',
  );
}

void _verifyOutlineWire(String wire) {
  final prompt = workStageFixturePrompt(wire);
  final row = prompt
      .split('\n')
      .singleWhere((line) => line.startsWith('{"outlineRange":'));
  final scope = jsonDecode(row) as Map;
  expect(scope['outlineRange'], [2, 3]);
  final chapters = scope['chapters'] as List;
  expect(chapters.map((chapter) => chapter['chapter']), [2, 3]);
  expect(chapters.first['opening'], BookWorkContinuityFixture.funeralBody);
  expect(chapters.last['opening'], BookWorkContinuityFixture.inheritBody);
  expect(prompt, contains(_outlineTemplate));
  expect(prompt, contains(_outlineGoal));
  expect(prompt, contains(BookWorkContinuityFixture.rescuedBody));
  expect(prompt, contains(BookWorkStageFixture.locked));
  expect(prompt, contains(_outlineScopedFact));
  expect(prompt, isNot(contains(_outlineFutureFact)));
  expect(prompt, isNot(contains(BookWorkContinuityFixture.lateBody)));
}

Future<void> _openOutlineEditor(WidgetTester tester) async {
  final button = find.widgetWithText(FilledButton, '编辑生成的提纲');
  await _tap(tester, await _revealStageControl(tester, button));
  await _until(tester, () => find.text('提纲名称').evaluate().isNotEmpty);
  expect(_plannerField(tester, '提纲名称'), _outlineName);
  expect(_plannerField(tester, '提纲内容'), contains(_outlineIssue));
  expect(find.text('第 2–3 章'), findsWidgets);
}

Future<void> _expectNoOutlineSaved(BookWorkStageFixture fixture) async {
  final work = fixture.work;
  expect(await work.variants(1).workBranches(work.token), [fixture.branch]);
}

Future<String> _verifySavedGeneratedOutline(
  BookWorkStageFixture fixture,
) async {
  final work = fixture.work;
  final branch = (await work.variants(1).workBranches(work.token)).single;
  expect(branch.id, fixture.branch.id);
  expect(branch.count, fixture.branch.count + 1);
  final reading = await work.reading(branch, number: 2);
  final notes = await reading.storyIndex(2, 3, work.token);
  final saved = notes.notes.singleWhere(
    (note) => note.entry.subject == _editedOutlineName,
  );
  expect(saved.chapter.id, work.at(2).id);
  expect(saved.entry.activeChapters, (first: 2, last: 3));
  expect(saved.entry.content, _editedOutlineText);
  expect(
    await reading.storyEvidence(saved, work.token),
    BookWorkContinuityFixture.funeralBody,
  );
  final original = await BookReadingSnapshotReader(
    work.services.books,
  ).readLocal(work.book, work.at(2), work.token);
  expect(original.body, BookWorkContinuityFixture.funeralBody);
  return saved.entry.id;
}

Future<String> _writeFromGeneratedOutline(WidgetTester tester) async {
  expect(_plannerField(tester, '生成起始章'), '2');
  await _stageField(tester, '生成结束章', '2');
  await _tapActiveTrial(tester, '下一步核对依赖');
  await _tapActiveTrial(tester, '确认范围与依赖');
  await _tapActiveTrial(tester, '准备模型请求');
  final wire = await _stageRequestJson(tester, 2);
  final prompt = workStageFixturePrompt(wire);
  expect(prompt, contains(_editedOutlineName));
  expect(prompt, contains('乙先藏起钥匙'));
  expect(prompt, isNot(contains(_outlineTemplate)));
  await _tapActiveTrial(tester, '确认本批生成');
  await _until(
    tester,
    () => find.text('采用所选章节').hitTestable().evaluate().length == 1,
  );
  await _chooseStageDraft(tester, 2);
  await _tapActiveTrial(tester, '采用所选章节');
  await _until(
    tester,
    () => find.text('采用前核对').hitTestable().evaluate().length == 1,
  );
  expect(
    _plannerField(tester, '阶段汇总'),
    contains(BookWorkStageFixture.summaries[2]!),
  );
  await _stageField(tester, '阶段汇总', _editedOutlineSummary);
  await _tapActiveTrial(tester, '确认采用');
  await _until(
    tester,
    () => find.text(_editedOutlineName).hitTestable().evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
  await _tapActiveTrial(tester, '关闭');
  await _until(
    tester,
    () =>
        _viewport(tester)?.text.contains(BookWorkStageFixture.drafts[2]!) ??
        false,
    failure: () => _trialDialogState(tester),
  );
  await _jumpContinuity(tester, 3, BookWorkContinuityFixture.inheritBody);
  return wire;
}

Future<void> _verifyReopenedOutlineAdoption(
  AppServices services,
  BookWorkStageFixture fixture,
  String outlineId,
) async {
  final work = fixture.work;
  final books = services.books;
  final token = CancellationToken();
  final versions = BookChapterVariants(books, work.book, work.at(2));
  final branch = (await versions.workBranches(token)).single;
  expect(branch.id, fixture.branch.id);
  expect(branch.count, fixture.branch.count + 2);
  final source = await versions.openWorkVersion(branch.id, null, token);
  final reading = BookWorkReading.fromWork(
    variants: versions,
    branch: source.branch,
    revision: source.revision,
    edition: source.edition,
  );
  expect(
    (await reading.read(work.at(2), token)).body,
    BookWorkStageFixture.drafts[2],
  );
  expect(
    (await reading.read(work.at(3), token)).body,
    BookWorkContinuityFixture.inheritBody,
  );
  final notes = await reading.storyIndex(2, 3, token);
  final outline = notes.notes.singleWhere((note) => note.entry.id == outlineId);
  expect(outline.entry.content, _editedOutlineText);
  final checkpoint = await reading.readStageCheckpoint(branch.head!, 3, token);
  expect(checkpoint.chapters, [2]);
  expect(checkpoint.summary, _editedOutlineSummary);
  final original = await BookReadingSnapshotReader(
    books,
  ).readLocal(work.book, work.at(2), token);
  expect(original.body, BookWorkContinuityFixture.funeralBody);
  final task = (await BookWorkStageTasks(
    books.store,
  ).list(work.book, token.check)).single;
  expect(task.outlineId, outlineId);
  expect(task.outlineChapter, work.at(2).id);
  expect((task.scope.range.first, task.scope.range.last), (2, 2));
  expect(task.completed, {2});
  expect(task.usedCalls, 1);
  expect(task.adopted, (branch: branch.id, revision: source.revision.id));

  final prior = await versions.openWorkVersion(branch.id, task.head, token);
  final history = BookWorkReading.fromWork(
    variants: versions,
    branch: prior.branch,
    revision: prior.revision,
    edition: prior.edition,
  );
  final historicalNotes = await history.storyIndex(2, 3, token);
  final historicalOutline = historicalNotes.notes.singleWhere(
    (note) => note.entry.id == outlineId,
  );
  expect(
    await history.storyEvidence(historicalOutline, token),
    BookWorkContinuityFixture.funeralBody,
  );
}

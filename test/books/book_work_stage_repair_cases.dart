part of 'book_work_stage_tasks_test.dart';

const _repairSubject = '渡口通行暗号';
const _repairOriginal = '以蓝帆表示放行';
const _repairCurrent = '以红帆表示放行';
const _repairRequirement = '保持渡口与旧仓的方位';
const _repairGoal = '沿用旧仓的交接结论';
const _repairSecondSummary = '改由红帆发出信号';

String _repairReply(String text, String summary) => jsonEncode({
  'text': text,
  'summary': summary,
  'facts': [],
  'unresolved': [],
});

Future<BookWorkBranch> _saveRepairFact(
  BookChapterVariants variants,
  BookWorkBranch branch,
  CancellationToken token, {
  BookStoryEntry? before,
  bool checked = true,
}) => variants.saveWorkStoryEntry(
  expected: branch,
  chapterId: variants.chapter.id,
  entry: BookStoryEntry(
    id: before?.id ?? '',
    kind: BookStoryEntryKind.fact,
    subject: _repairSubject,
    property: '灯号',
    content: before == null ? _repairOriginal : _repairCurrent,
    checked: checked,
    activeChapters: (first: 2, last: 2),
  ),
  entryDigest: before?.digest,
  token: token,
);

Future<BookWorkStagePlan> _prepareRepairFixturePlan(
  _StageDisk disk,
  BookWorkReading reading,
  BookWorkBranch branch,
  BookWorkStageScope scope,
) async {
  final notes = (await reading.storyIndex(1, 1, disk.token)).notes;
  return BookWorkStagePlan.prepare(
    reading: reading,
    branch: branch,
    outline: notes.singleWhere(
      (item) => item.entry.subject == BookWorkStageFixture.name,
    ),
    scope: scope,
    limits: disk.assistant.budget,
    checkScope: (_) {},
    token: disk.token,
  );
}

Future<BookWorkStageRun> _startRepairFixtureRun(
  _StageDisk disk,
  BookWorkReading reading,
  BookWorkBranch branch,
  BookWorkStageScope scope,
) async {
  final plan = await _prepareRepairFixturePlan(disk, reading, branch, scope);
  final authorization = plan.authorization(plan.chapters.first);
  final binding = await authorization.inspect(ModelScene.rewrite);
  final task = await disk.tasks.begin(
    plan,
    binding,
    () => authorization.checkAllowed(binding),
  );
  return BookWorkStageRun(plan, binding, disk.assistant, task: task);
}

Future<void> _verifyAdoptedStageRepair() async {
  final disk = await _StageDisk.open();
  final token = disk.token;
  final seed = await disk.seed(requests: 1, single: true);
  final source = disk.variants(seed.book, seed.chapter);
  final branch = await _saveRepairFact(source, seed.run.plan.branch, token);
  final reading = await _stageSummaryEdition(disk, seed, branch);
  final note = (await reading.storyIndex(
    1,
    2,
    token,
  )).notes.singleWhere((item) => item.entry.subject == _repairSubject);
  disk.replyOverrides[4] = _repairReply('守望人等待木桥上的信号。', '守望人留下接应记录');
  final initial = await _startRepairFixtureRun(
    disk,
    reading,
    branch,
    BookWorkStageScope(
      range: (first: 2, last: 4, factsFrom: 1),
      dependencies: const {
        4: {2, 3},
      },
      instructions: BookWorkStageInstructions(
        stage: _repairRequirement,
        chapters: const {4: _repairGoal},
      ),
      budget: const BookAssistantBudget(requests: 3),
    ),
  );
  final starting = await initial.prepareNext(token);
  expect(starting.calls, 2);
  expect(
    workStageFixturePrompt(starting.requests.first.preview.request.jsonBody),
    contains(_repairOriginal),
  );
  await initial.execute(starting, token, canDispatch: _allow);
  await initial.execute(
    await initial.prepareNext(token),
    token,
    canDispatch: _allow,
  );
  final original = await initial.adopt({2, 3, 4}, token);
  final edited = await _checkUnreviewedRepairFact(
    disk,
    seed,
    original,
    note.entry,
  );
  final current = await _stageSummaryEdition(disk, seed, edited);
  final kept = (await current.adoptedChanges([3], 4, token)).single;
  final repair = await BookWorkStageRepair.prepare(
    current,
    original.head!,
    5,
    disk.assistant.budget,
    (_) => token.check(),
    token,
  );
  expect(repair.original?.adopted?.revision, original.head);
  expect(repair.seed.numbers, [2, 4]);
  expect(repair.kept, [3]);
  expect(repair.stage.repairChapters, [2, 4]);
  expect(repair.seed.predecessors(4), [2]);
  expect(repair.seed.retainedDependencies[4], [3]);
  expect(repair.seed.chapterCount, 2);
  expect(repair.seed.chapterLabel, '第 2、4 章');
  expect(repair.seed.instructions.chapters, {4: _repairGoal});
  final encoded = repair.seed.toJson();
  expect(BookWorkStageScope.fromJson(encoded).toJson(), encoded);
  expect(
    () => BookWorkStageScope.fromJson({
      ...encoded,
      'targets': [2, 2, 4],
    }),
    throwsFormatException,
  );
  expect(disk.calls.map((call) => call.chapter), [2, 3, 4]);
  final fixed = await _completeSparseRepair(
    disk,
    seed,
    edited,
    repair.seed,
    current,
  );
  await _verifySparseRepairVersions(disk, seed, original, fixed, kept);
  expect(disk.calls.map((call) => call.chapter), [2, 3, 4, 2, 4]);
  debugPrintSynchronously(
    'ZP_ADOPTED_STAGE_REPAIR_VERIFIED targets=2,4 kept=3 newerInputs=true '
    'sameBranch=true resumed=true affectedOnly=true archive=18 calls=2 reviewedFacts=true',
  );
}

Future<BookWorkBranch> _checkUnreviewedRepairFact(
  _StageDisk disk,
  _Seed seed,
  BookWorkBranch original,
  BookStoryEntry fact,
) async {
  final token = disk.token;
  final variants = disk.variants(seed.book, seed.chapter);
  final unchecked = await _saveRepairFact(
    variants,
    original,
    token,
    before: fact,
    checked: false,
  );
  final reading = await _stageSummaryEdition(disk, seed, unchecked);
  final repair = await BookWorkStageRepair.prepare(
    reading,
    original.head!,
    5,
    disk.assistant.budget,
    (_) => token.check(),
    token,
  );
  await expectLater(
    _prepareRepairFixturePlan(disk, reading, unchecked, repair.seed),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('变更设定未进入请求'),
      ),
    ),
  );
  final omission = BookWorkStageScope.fromJson({
    ...repair.seed.toJson(),
    'allowOmittedRepairFacts': true,
  });
  final planned = await _prepareRepairFixturePlan(
    disk,
    reading,
    unchecked,
    omission,
  );
  expect(planned.chapters.first.facts.json, isNot(contains(_repairCurrent)));
  final note = (await reading.storyIndex(
    1,
    2,
    token,
  )).notes.singleWhere((item) => item.entry.id == fact.id);
  return _saveRepairFact(variants, unchecked, token, before: note.entry);
}

Future<BookWorkBranch> _completeSparseRepair(
  _StageDisk disk,
  _Seed seed,
  BookWorkBranch edited,
  BookWorkStageScope scope,
  BookWorkReading reading,
) async {
  final token = disk.token;
  disk.replyOverrides[2] = _repairReply('守卫按红帆的信号开放渡口。', _repairSecondSummary);
  disk.replyOverrides[4] = _repairReply('守望人结合渡口信号与旧仓记录完成接应。', '两条换班消息已核对');
  final run = await _startRepairFixtureRun(disk, reading, edited, scope);
  final first = await run.prepareNext(token);
  expect(first.requests.map((item) => item.chapter.number), [2]);
  final firstPrompt = workStageFixturePrompt(
    first.requests.single.preview.request.jsonBody,
  );
  expect(firstPrompt, contains(_repairCurrent));
  expect(firstPrompt, isNot(contains(_repairOriginal)));
  expect(firstPrompt, contains(_repairRequirement));
  expect(firstPrompt, isNot(contains(BookWorkStageFixture.summaries[3]!)));
  await run.execute(first, token, canDispatch: _allow);
  final task = (await disk.tasks.resumable(
    seed.book,
    reading.live!,
    token.check,
  )).single;
  expect(task.completed, {2});
  await disk.restart();
  final reopened = await disk.reopen(seed.book, seed.chapter, task.id);
  final remaining = await reopened.prepareNext(token);
  expect(remaining.requests.map((item) => item.chapter.number), [4]);
  final prompt = workStageFixturePrompt(
    remaining.requests.single.preview.request.jsonBody,
  );
  expect(prompt, contains(_repairSecondSummary));
  expect(prompt, contains(BookWorkStageFixture.summaries[3]!));
  expect(prompt, contains(_repairGoal));
  expect(prompt, isNot(contains(BookWorkStageFixture.summaries[2]!)));
  await reopened.execute(remaining, token, canDispatch: _allow);
  expect(reopened.canAdopt({4}), isFalse);
  final fixed = await reopened.adopt({2, 4}, token);
  expect(fixed.id, edited.id);
  expect(fixed.count, edited.count + 2);
  return fixed;
}

Future<void> _verifySparseRepairVersions(
  _StageDisk disk,
  _Seed seed,
  BookWorkBranch before,
  BookWorkBranch fixed,
  BookWorkAdoptedChange kept,
) async {
  final token = disk.token;
  final reading = await _stageSummaryEdition(disk, seed, fixed);
  expect((await reading.adoptedChanges([3], 4, token)).single, kept);
  expect(reading.stageCheckpoint(before.head!, 5)?.repairChapters, isEmpty);
  expect(reading.stageCheckpoint(fixed.head!, 5)?.repairs, before.head);
  expect(reading.stageCheckpoint(fixed.head!, 5)?.current, isTrue);
  final chapter = reading.chapters[2];
  final shown = (await reading.read(chapter, token)).body;
  final edited = await disk
      .variants(seed.book, chapter)
      .adoptWorkDraft(
        branchId: fixed.id,
        edition: fixed.head!,
        anchor: workDraftChapter(
          seed.book.id,
          chapter.id,
          reading.scope,
          shown,
        ).anchor(chapter.id, 0, shown.length),
        draft: '库房改在旧仓隔壁登记新消息。',
        token: token,
      );
  final current = await _stageSummaryEdition(disk, seed, edited);
  expect(current.stageCheckpoint(fixed.head!, 5)?.repairChapters, [4]);
  expect(current.stageInputsChangedForChapter(current.chapters[1]), isFalse);
  expect(current.stageInputsChangedForChapter(current.chapters[3]), isTrue);
  await _verifySparseRepairArchive(disk, seed, fixed, edited, current);
}

Future<void> _verifySparseRepairArchive(
  _StageDisk disk,
  _Seed seed,
  BookWorkBranch fixed,
  BookWorkBranch edited,
  BookWorkReading current,
) async {
  final token = disk.token;
  final file = File('${disk.root.path}/stage-repair.zpwork');
  await withBookArchiveOutput(
    file,
    (output) => disk
        .variants(seed.book, seed.chapter)
        .backupWorkBranch(edited, token, visible: () => true, output: output),
  );
  expect(await bookArchiveVersion(file), 18);
  final library = current.books.localBooks;
  final preview = await library.previewArchive(file, token);
  final manifest = preview.work.toJson();
  final checkpoints = manifest['stageCheckpoints'] as Map;
  for (final row in checkpoints.values.cast<List>()) {
    row[4] =
        const []; // Exercise a package containing links without fact or shared inputs.
  }
  final links = (checkpoints[fixed.head!] as List)[5] as List;
  expect(
    BookWorkArchive.fromJson(manifest).stageCheckpoints[fixed.head!]?.links,
    isNotNull,
  );
  final originalStage = links.first;
  links[0] = fixed.head!;
  expect(() => BookWorkArchive.fromJson(manifest), throwsFormatException);
  links[0] = originalStage;
  (links.last as List)[2] = 1; // Chapter 3 cannot be material for chapter 2.
  expect(() => BookWorkArchive.fromJson(manifest), throwsFormatException);
  final restored = await library.restoreArchive(preview, token);
  final recovered = BookWorkReading.fromArchive(
    books: current.books,
    book: restored,
    work: preview.work,
    branch: preview.work.primary,
    version: preview.work.history.length,
  );
  expect(recovered.stageCheckpoint(fixed.head!, 5)?.repairChapters, [4]);
  expect(
    recovered.stageInputsChangedForChapter(recovered.chapters[1]),
    isFalse,
  );
}

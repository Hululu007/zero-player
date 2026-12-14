part of 'book_work_stage_tasks_test.dart';

const _usedFactTitle = '东门灯牌';
const _usedFactBefore = '入夜显示蓝色灯号';
const _usedFactAfter = '入夜改为红色灯号';
const _unusedFactTitle = '第四章备用门牌';

typedef _PreparedStageFacts = ({
  _StageDisk disk,
  _Seed seed,
  BookWorkBranch stage,
  BookWorkBranch downstream,
  BookWorkStoryNote used,
  BookWorkStoryNote unused,
});

Future<_PreparedStageFacts> _prepareStageFacts() async {
  final disk = await _StageDisk.open();
  final seed = await disk.seed(requests: 1, single: true);
  final variants = disk.variants(seed.book, seed.chapter);
  final withUsed = await _saveStageFact(
    variants,
    seed.run.plan.branch,
    disk.token,
    title: _usedFactTitle,
    content: _usedFactBefore,
    first: 3,
  );
  final branch = await _saveStageFact(
    variants,
    withUsed,
    disk.token,
    title: _unusedFactTitle,
    content: '备用标签归档于木架',
    first: 4,
  );
  final reading = await _stageSummaryEdition(disk, seed, branch);
  final notes = (await reading.storyIndex(1, 4, disk.token)).notes;
  BookWorkStoryNote find(String title) =>
      notes.singleWhere((item) => item.entry.subject == title);
  final stage = await _writeStageUsingFact(
    disk,
    reading,
    branch,
    find(BookWorkStageFixture.name),
  );
  disk.replyOverrides[4] = jsonEncode({
    'text': '远处的守望人写下了接应记录。',
    'summary': '接应记录已保存',
    'facts': [],
    'unresolved': [],
  });
  final downstream = await _adoptImpactStage(
    disk,
    seed,
    stage,
    4,
    previous: stage.head,
  );
  return (
    disk: disk,
    seed: seed,
    stage: stage,
    downstream: downstream,
    used: find(_usedFactTitle),
    unused: find(_unusedFactTitle),
  );
}

Future<BookWorkBranch> _saveStageFact(
  BookChapterVariants variants,
  BookWorkBranch branch,
  CancellationToken token, {
  required String title,
  required String content,
  required int first,
  BookStoryEntry? previous,
}) => variants.saveWorkStoryEntry(
  expected: branch,
  chapterId: variants.chapter.id,
  entry: BookStoryEntry(
    id: previous?.id ?? '',
    kind: BookStoryEntryKind.fact,
    subject: title,
    property: '灯号',
    content: content,
    checked: true,
    activeChapters: (first: first, last: null),
  ),
  entryDigest: previous?.digest,
  token: token,
);

Future<BookWorkBranch> _writeStageUsingFact(
  _StageDisk disk,
  BookWorkReading reading,
  BookWorkBranch branch,
  BookWorkStoryNote outline,
) async {
  final plan = await BookWorkStagePlan.prepare(
    reading: reading,
    branch: branch,
    outline: outline,
    scope: BookWorkStageScope(
      range: (first: 2, last: 3, factsFrom: 1),
      dependencies: const {},
      budget: const BookAssistantBudget(requests: 2),
    ),
    limits: disk.assistant.budget,
    checkScope: (_) {},
    token: disk.token,
  );
  final authorization = plan.authorization(plan.chapters.first);
  final binding = await authorization.inspect(ModelScene.rewrite);
  final run = BookWorkStageRun(plan, binding, disk.assistant);
  final wave = await run.prepareNext(disk.token);
  expect(wave.requests.map((item) => item.chapter.number), [2, 3]);
  for (final item in wave.requests) {
    final prompt = workStageFixturePrompt(item.preview.request.jsonBody);
    expect(prompt.contains(_usedFactBefore), item.chapter.number == 3);
    expect(prompt, isNot(contains(_unusedFactTitle)));
  }
  await run.execute(wave, disk.token, canDispatch: _allow);
  return run.adopt({2, 3}, disk.token);
}

Future<void> _verifyStageFacts() async {
  final prepared = await _prepareStageFacts();
  final disk = prepared.disk;
  final seed = prepared.seed;
  final variants = disk.variants(seed.book, seed.chapter);
  final unusedEdit = await _saveStageFact(
    variants,
    prepared.downstream,
    disk.token,
    title: _unusedFactTitle,
    content: '备用标签改放杂物房',
    first: 4,
    previous: prepared.unused.entry,
  );
  final unchanged = await _stageSummaryEdition(disk, seed, unusedEdit);
  expect(unchanged.stageCheckpoint(prepared.stage.head!, 5)?.current, isTrue);
  expect(
    unchanged.stageCheckpoint(prepared.downstream.head!, 5)?.current,
    isTrue,
  );
  final usedEdit = await _saveStageFact(
    variants,
    unusedEdit,
    disk.token,
    title: _usedFactTitle,
    content: _usedFactAfter,
    first: 3,
    previous: prepared.used.entry,
  );
  await disk.restart();
  final current = await _stageSummaryEdition(disk, seed, usedEdit);
  await _expectStageFactImpact(prepared, current);
  await _checkStageFactArchive(prepared, current, usedEdit);
  await _checkStageFactRollbackAndLock(prepared, usedEdit, unusedEdit);
  expect(disk.calls.map((item) => item.chapter), unorderedEquals([2, 3, 4]));
  debugPrintSynchronously(
    'ZP_STAGE_FACTS_VERIFIED source=1 used=3 unaffected=2 downstream=4 '
    'compare=true reopened=true archive=17 rollback=true private=true',
  );
}

Future<void> _expectStageFactImpact(
  _PreparedStageFacts prepared,
  BookWorkReading reading,
) async {
  final token = prepared.disk.token;
  final revision = prepared.stage.head!;
  final stage = reading.stageCheckpoint(revision, 5)!;
  expect(stage.current, isFalse);
  expect(stage.changedFacts, isTrue);
  expect(stage.changedMembers, isFalse);
  final change = stage.factChanges.single;
  expect(change.use.id, prepared.used.entry.id);
  expect(change.chapter, 1);
  expect(change.targets, [3]);
  expect(reading.stageInputsChangedForChapter(reading.chapters[1]), isFalse);
  expect(reading.stageInputsChangedForChapter(reading.chapters[2]), isTrue);
  expect(reading.stageInputsChangedForChapter(reading.chapters[3]), isTrue);
  expect(reading.writingProgress(4).counts(), (
    adopted: 2,
    review: 2,
    unwritten: 0,
    unavailable: 0,
  ));
  expect(reading.stageCheckpointsBefore(3, needsRepair: true), isEmpty);
  expect(
    reading
        .stageCheckpointsBefore(4, needsRepair: true)
        .map((item) => item.revision),
    [revision],
  );
  expect(
    reading.stageCheckpoint(prepared.downstream.head!, 5)?.changedEarlierStage,
    isTrue,
  );
  expect(
    reading.stageCheckpoint(prepared.downstream.head!, 5)?.changedFacts,
    isFalse,
  );
  await expectLater(
    reading.readStageCheckpoint(revision, 5, token),
    throwsFormatException,
  );
  final historical = await reading.readStageCheckpoint(
    revision,
    5,
    token,
    reviewOriginal: true,
  );
  expect(historical.chapters, [2, 3]);
  final comparison = await reading.compareStageFact(
    revision,
    5,
    change.use,
    token,
  );
  expect(comparison.previous()?.content, _usedFactBefore);
  expect(comparison.current()?.content, _usedFactAfter);
}

Future<void> _checkStageFactArchive(
  _PreparedStageFacts prepared,
  BookWorkReading current,
  BookWorkBranch branch,
) async {
  final disk = prepared.disk;
  final token = disk.token;
  final file = File('${disk.root.path}/stage-facts.zpwork');
  await withBookArchiveOutput(
    file,
    (output) => disk
        .variants(prepared.seed.book, prepared.seed.chapter)
        .backupWorkBranch(branch, token, visible: () => true, output: output),
  );
  expect(await bookArchiveVersion(file), 17);
  final library = current.books.localBooks;
  final preview = await library.previewArchive(file, token);
  final work = preview.work;
  _rejectMisboundFact(work, prepared);
  final book = await library.restoreArchive(preview, token);
  final recovered = BookWorkReading.fromArchive(
    books: current.books,
    book: book,
    work: work,
    branch: work.primary,
    version: work.history.length,
  );
  await _expectStageFactImpact(prepared, recovered);
}

void _rejectMisboundFact(BookWorkArchive work, _PreparedStageFacts prepared) {
  List usedFact(Map<String, Object?> manifest) {
    final stage =
        (manifest['stageCheckpoints'] as Map)[prepared.stage.head!] as List;
    final facts = (stage[4] as List)[2] as List;
    return facts.cast<List>().singleWhere(
      (row) => row[1] == prepared.used.entry.id,
    );
  }

  final wrongDigest = work.toJson();
  usedFact(wrongDigest)[2] = 'f' * 64;
  expect(() => BookWorkArchive.fromJson(wrongDigest), throwsFormatException);
  final outOfScope = work.toJson();
  usedFact(outOfScope)[3] = 1;
  expect(() => BookWorkArchive.fromJson(outOfScope), throwsFormatException);
}

Future<void> _checkStageFactRollbackAndLock(
  _PreparedStageFacts prepared,
  BookWorkBranch changed,
  BookWorkBranch before,
) async {
  final disk = prepared.disk;
  final seed = prepared.seed;
  final snapshot = await _stageSummaryEdition(disk, seed, changed);
  final issue = snapshot
      .stageCheckpoint(prepared.stage.head!, 5)!
      .factChanges
      .single;
  final comparison = await snapshot.compareStageFact(
    prepared.stage.head!,
    5,
    issue.use,
    disk.token,
  );
  final store = disk.services.books.store;
  await store.vault.create('stage-facts-private-test');
  await store.moveToVault(seed.book);
  final private = await _stageSummaryEdition(disk, seed, changed);
  await _expectStageFactImpact(prepared, private);
  await expectLater(
    BackupService(disk.services.db).export(),
    completion(isNot(contains(_usedFactAfter))),
  );
  store.vault.lock();
  expect(comparison.previous(), isNull);
  expect(comparison.current(), isNull);
  expect(await store.vault.unlock('stage-facts-private-test'), isTrue);
  final restored = await disk
      .variants(seed.book, seed.chapter)
      .rollbackWorkBranch(
        expected: changed,
        revision: before.head!,
        token: disk.token,
      );
  final reading = await _stageSummaryEdition(disk, seed, restored);
  expect(reading.stageCheckpoint(prepared.stage.head!, 5)?.current, isTrue);
  expect(
    reading.stageCheckpoint(prepared.downstream.head!, 5)?.current,
    isTrue,
  );
}

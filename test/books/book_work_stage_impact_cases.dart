part of 'book_work_stage_tasks_test.dart';

typedef _StageImpactChain = ({
  _StageDisk disk,
  _Seed seed,
  BookWorkBranch first,
  BookWorkBranch second,
  BookWorkBranch third,
  BookWorkBranch independent,
});

Future<_StageImpactChain> _seedStageImpactChain() async {
  final disk = await _StageDisk.open();
  final seed = await disk.seed(requests: 1, single: true);
  final token = disk.token;
  await seed.run.execute(
    await seed.run.prepareNext(token),
    token,
    canDispatch: _allow,
  );
  final first = await seed.run.adopt({1}, token);
  final second = await _adoptImpactStage(
    disk,
    seed,
    first,
    2,
    previous: first.head,
    adoptedChapters: const [1],
  );
  final third = await _adoptImpactStage(
    disk,
    seed,
    second,
    3,
    previous: second.head,
  );
  disk.replyOverrides[4] = jsonEncode({
    'text': '第四章独立写另一个港口。',
    'summary': '另一个港口独立验收',
    'facts': [],
    'unresolved': [],
  });
  final independent = await _adoptImpactStage(disk, seed, third, 4);
  return (
    disk: disk,
    seed: seed,
    first: first,
    second: second,
    third: third,
    independent: independent,
  );
}

Future<BookWorkBranch> _adoptImpactStage(
  _StageDisk disk,
  _Seed seed,
  BookWorkBranch branch,
  int number, {
  String? previous,
  List<int> adoptedChapters = const [],
}) async {
  final reading = await _stageSummaryEdition(disk, seed, branch);
  final notes = (await reading.storyIndex(1, 1, disk.token)).notes;
  final outline = notes.singleWhere(
    (item) =>
        item.entry.kind == BookStoryEntryKind.outline &&
        item.entry.subject == BookWorkStageFixture.name,
  );
  final plan = await BookWorkStagePlan.prepare(
    reading: reading,
    branch: branch,
    outline: outline,
    scope: BookWorkStageScope(
      range: (first: number, last: number, factsFrom: number),
      dependencies: const {},
      budget: const BookAssistantBudget(requests: 1),
      adoptedChapters: adoptedChapters,
      previousStage: previous,
    ),
    limits: disk.assistant.budget,
    checkScope: (_) {},
    token: disk.token,
  );
  final authorization = plan.authorization(plan.chapters.single);
  final binding = await authorization.inspect(ModelScene.rewrite);
  final record = await disk.tasks.begin(
    plan,
    binding,
    () => authorization.checkAllowed(binding),
  );
  final run = BookWorkStageRun(plan, binding, disk.assistant, task: record);
  await run.execute(
    await run.prepareNext(disk.token),
    disk.token,
    canDispatch: _allow,
  );
  return run.adopt({number}, disk.token);
}

Future<void> _verifyStageImpact() async {
  final chain = await _seedStageImpactChain();
  final disk = chain.disk;
  final seed = chain.seed;
  final independent = chain.independent;
  final token = disk.token;
  final before = await _stageSummaryEdition(disk, seed, independent);
  expect(
    before.stageCheckpointsBefore(5).where((item) => item.current),
    hasLength(4),
  );
  final chapter = seed.chapter;
  final shown = (await before.read(chapter, token)).body;
  final changed = await disk
      .variants(seed.book, chapter)
      .adoptWorkDraft(
        branchId: independent.id,
        edition: independent.head!,
        anchor: workDraftChapter(
          seed.book.id,
          chapter.id,
          before.scope,
          shown,
        ).anchor(chapter.id, 0, shown.length),
        draft: '甲改从内河前往另一座码头。',
        token: token,
      );
  await disk.restart();
  final current = await _stageSummaryEdition(disk, seed, changed);
  await _expectStageImpact(current, chain);
  await _checkStageImpactArchive(current, changed, chain);
  await _checkStageImpactVersions(changed, chain);
  expect(disk.calls.map((item) => item.chapter), [1, 2, 3, 4]);
  debugPrintSynchronously(
    'ZP_STAGE_IMPACT_VERIFIED inputs=2 propagated=2 independent=1 '
    'reopened=true fork=true rollback=true archive=17 legacy=16',
  );
}

Future<void> _expectStageImpact(
  BookWorkReading current,
  _StageImpactChain chain,
) async {
  final first = chain.first.head!;
  final second = chain.second.head!;
  final third = chain.third.head!;
  final independent = chain.independent.head!;
  final stageA = current.stageCheckpoint(first, 5)!;
  final stageB = current.stageCheckpoint(second, 5)!;
  final stageC = current.stageCheckpoint(third, 5)!;
  expect(stageA.changedMembers, isTrue);
  expect(stageB.current, isFalse);
  expect(stageB.changedMembers, isFalse);
  expect(stageB.changedEarlierNumbers, [1]);
  expect(stageB.changedEarlierStage, isTrue);
  expect(stageC.current, isFalse);
  expect(stageC.changedEarlierNumbers, isEmpty);
  expect(stageC.changedEarlierStage, isTrue);
  expect(current.stageCheckpoint(independent, 5)?.current, isTrue);
  expect(current.stageInputsChangedForChapter(current.chapters[1]), isTrue);
  expect(current.stageInputsChangedForChapter(current.chapters[2]), isTrue);
  expect(current.stageInputsChangedForChapter(current.chapters[3]), isFalse);
  final token = chain.disk.token;
  await expectLater(
    current.readStageCheckpoint(third, 5, token),
    throwsFormatException,
  );
  final old = await current.readStageCheckpoint(
    third,
    5,
    token,
    reviewOriginal: true,
  );
  expect(old.summary, contains(BookWorkStageFixture.summaries[3]!));
  expect(
    (await current.read(current.chapters[2], token)).body,
    BookWorkStageFixture.drafts[3],
  );
}

Future<void> _checkStageImpactVersions(
  BookWorkBranch changed,
  _StageImpactChain chain,
) async {
  final disk = chain.disk;
  final seed = chain.seed;
  final variants = disk.variants(seed.book, seed.chapter);
  final fork = await variants.forkWorkBranch(
    source: changed,
    revision: chain.third.head!,
    name: '保留原衔接',
    token: disk.token,
  );
  final forkReading = await _stageSummaryEdition(disk, seed, fork);
  expect(forkReading.stageCheckpoint(chain.third.head!, 5)?.current, isTrue);
  final rolledBack = await variants.rollbackWorkBranch(
    expected: changed,
    revision: chain.independent.head!,
    token: disk.token,
  );
  final read = await _stageSummaryEdition(disk, seed, rolledBack);
  expect(
    read.stageCheckpointsBefore(5).where((item) => item.current),
    hasLength(4),
  );
  expect(read.stageInputsChangedForChapter(read.chapters[2]), isFalse);
}

Future<void> _checkStageImpactArchive(
  BookWorkReading current,
  BookWorkBranch branch,
  _StageImpactChain chain,
) async {
  final disk = chain.disk;
  final token = disk.token;
  final file = File('${disk.root.path}/stage-influence.zpwork');
  await withBookArchiveOutput(
    file,
    (output) => disk
        .variants(chain.seed.book, chain.seed.chapter)
        .backupWorkBranch(branch, token, visible: () => true, output: output),
  );
  expect(await bookArchiveVersion(file), 17);
  final books = current.books;
  final library = books.localBooks;
  final preview = await library.previewArchive(file, token);
  final work = preview.work;
  final inputs = work.stageCheckpoints[chain.second.head!]!.inputs!;
  expect(inputs.stage, chain.first.head);
  expect(inputs.chapters.single.chapter, current.chapters.first.id);
  final older = File('${disk.root.path}/stage-influence-v16.zpwork');
  await writeProjectedNetworkWorkArchive(
    file,
    older,
    token,
    withoutStageFactInputs,
  );
  expect(await bookArchiveVersion(older), 16);
  final legacy = await library.previewArchive(older, token);
  expect(
    legacy.work.stageCheckpoints[chain.second.head!]?.inputs?.stage,
    chain.first.head,
  );
  _expectInvalidStageArchiveInputs(work, chain);
  final book = await library.restoreArchive(preview, token);
  final restored = BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: work,
    branch: work.primary,
    version: work.history.length,
  );
  await _expectStageImpact(restored, chain);
}

void _expectInvalidStageArchiveInputs(
  BookWorkArchive work,
  _StageImpactChain chain,
) {
  List inputRow(Map<String, Object?> manifest) =>
      ((manifest['stageCheckpoints'] as Map)[chain.second.head!] as List).last
          as List;
  final forward = work.toJson();
  inputRow(forward)[0] = chain.independent.head;
  expect(() => BookWorkArchive.fromJson(forward), throwsFormatException);
  final wrongEdition = work.toJson();
  ((inputRow(wrongEdition)[1] as List).single as List)[1] =
      work.history.last.chapterRevision;
  expect(() => BookWorkArchive.fromJson(wrongEdition), throwsFormatException);
}

Future<void> _verifyStageInputPolicy() async {
  final disk = await _StageDisk.open();
  await disk.services.db.write('INSERT OR REPLACE INTO app_meta VALUES (?,?)', [
    installationAccessKey,
    upgradedInstallationAccess,
  ]);
  await disk.restart();
  await disk.services.settings.update({'filterAdult': false});
  final seed = await disk.seed(requests: 1, single: true);
  final token = disk.token;
  await seed.run.execute(
    await seed.run.prepareNext(token),
    token,
    canDispatch: _allow,
  );
  final first = await seed.run.adopt({1}, token, stageSummary: '合成过滤标签为色情。');
  final second = await _adoptImpactStage(
    disk,
    seed,
    first,
    2,
    previous: first.head,
  );
  final reading = await _stageSummaryEdition(disk, seed, second);
  expect((await reading.readStageCheckpoint(second.head!, 3, token)).chapters, [
    2,
  ]);
  await disk.services.settings.update({'filterAdult': true});
  await expectLater(
    reading.readStageCheckpoint(second.head!, 3, token),
    throwsA(
      isA<ContentBlocked>().having(
        (error) => error.message,
        'message',
        '所用前文的阅读权限已变化',
      ),
    ),
  );
  expect(disk.calls.map((item) => item.chapter), [1, 2]);
}

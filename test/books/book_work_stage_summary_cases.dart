part of 'book_work_stage_tasks_test.dart';

const _stageCheckpointSummary = '灯号已成约定，下一阶段需核对码头来客🙂。';

Future<void> _verifyAdoptedStageSummary() async {
  final disk = await _StageDisk.open();
  final seed = await disk.seed(requests: 1, single: true);
  final token = disk.token;
  final summary = BookWorkStageFixture.summaries[1]!;
  await seed.run.execute(
    await seed.run.prepareNext(token),
    token,
    canDispatch: _allow,
  );
  expect(seed.run.draft(1)?.summary, summary);
  expect(
    (await seed.run.plan.reading.adoptedChanges(
      [1],
      2,
      token,
    )).single.stageSummary,
    isNull,
  );
  final adopted = await seed.run.adopt(
    {1},
    token,
    stageSummary: _stageCheckpointSummary,
  );
  await disk.restart();
  final shown = await _stageSummaryEdition(disk, seed, adopted);
  expect((await shown.read(seed.chapter, token)).stageSummary, summary);
  expect(
    (await shown.adoptedChanges([1], 2, token)).single.stageSummary,
    summary,
  );
  expect(shown.stageCheckpointsBefore(1), isEmpty);
  await _expectStageCheckpoint(shown, adopted.head!, token);
  await _verifyFollowingStageMaterial(disk, shown, adopted, summary);
  expect(disk.calls, hasLength(1));

  final variants = disk.variants(seed.book, seed.chapter);
  final reopened = await _stageSummaryEdition(disk, seed, adopted);
  final body = (await reopened.read(seed.chapter, token)).body;
  final anchor = workDraftChapter(
    seed.book.id,
    seed.chapter.id,
    reopened.scope,
    body,
  ).anchor(seed.chapter.id, 0, body.length);
  final rewritten = await variants.adoptWorkDraft(
    branchId: adopted.id,
    edition: adopted.head!,
    anchor: anchor,
    draft: '守门人换了一套全新的接应办法。',
    token: token,
  );
  final current = await _stageSummaryEdition(disk, seed, rewritten);
  expect((await current.read(seed.chapter, token)).stageSummary, isNull);
  expect(
    (await current.adoptedChanges([1], 2, token)).single.stageSummary,
    isNull,
  );
  await _expectPreviousStageVersion(current, adopted.head!, token);
  expect(
    (await (await _stageSummaryEdition(
      disk,
      seed,
      adopted,
    )).read(seed.chapter, token)).stageSummary,
    summary,
  );
  final recovered = await variants.rollbackWorkBranch(
    expected: rewritten,
    revision: adopted.head!,
    token: token,
  );
  final rolledBack = await _stageSummaryEdition(disk, seed, recovered);
  expect((await rolledBack.read(seed.chapter, token)).stageSummary, summary);
  await _expectStageCheckpoint(rolledBack, adopted.head!, token);
  await _verifyPrivateStageSummary(disk, seed, recovered, summary);
}

Future<void> _expectStageCheckpoint(
  BookWorkReading reading,
  String revision,
  CancellationToken token,
) async {
  final item = reading.stageCheckpointsBefore(2).single;
  expect(item.revision, revision);
  expect(item.current, isTrue);
  expect(item.chapters, [1]);
  final material = await reading.readStageCheckpoint(revision, 2, token);
  expect(material.title, BookWorkStageFixture.name);
  expect(material.summary, _stageCheckpointSummary);
}

Future<void> _expectPreviousStageVersion(
  BookWorkReading reading,
  String revision,
  CancellationToken token,
) async {
  expect(reading.stageCheckpoint(revision, 2)?.current, isFalse);
  await expectLater(
    reading.readStageCheckpoint(revision, 2, token),
    throwsFormatException,
  );
  final historical = await reading.readStageCheckpoint(
    revision,
    2,
    token,
    reviewOriginal: true,
  );
  expect(historical.summary, _stageCheckpointSummary);
}

Future<void> _verifyFollowingStageMaterial(
  _StageDisk disk,
  BookWorkReading reading,
  BookWorkBranch branch,
  String summary,
) async {
  final token = disk.token;
  final outlines = (await reading.storyIndex(1, 2, token)).notes;
  final outline = outlines.singleWhere(
    (item) =>
        item.entry.kind == BookStoryEntryKind.outline &&
        item.entry.subject == BookWorkStageFixture.name,
  );
  final plan = await BookWorkStagePlan.prepare(
    reading: reading,
    branch: branch,
    outline: outline,
    scope: BookWorkStageScope(
      range: (first: 2, last: 2, factsFrom: 2),
      dependencies: const {},
      budget: const BookAssistantBudget(requests: 1),
      adoptedChapters: const [1],
      previousStage: branch.head,
    ),
    limits: disk.assistant.budget,
    checkScope: (_) {},
    token: token,
  );
  final item = plan.chapters.single;
  final authorization = plan.authorization(item);
  final binding = await authorization.inspect(ModelScene.rewrite);
  final checkpoint = await disk.tasks.begin(
    plan,
    binding,
    () => authorization.checkAllowed(binding),
  );
  final run = BookWorkStageRun(plan, binding, disk.assistant, task: checkpoint);
  final wave = await run.prepareNext(token);
  final preview = wave.requests.single.preview;
  final prompt = workStageFixturePrompt(preview.request.jsonBody);
  expect(prompt, contains('"stageSummary":"$summary"'));
  expect(prompt, contains('"previousStage":'));
  expect(prompt, contains(_stageCheckpointSummary));
  expect(prompt, contains(BookWorkStageFixture.drafts[1]!));
  expect(prompt, isNot(contains(BookWorkStageFixture.summaries[3]!)));
  expect(run.usedCalls, 0);
  await disk.restart();
  final saved = await disk.reopen(reading.book, item.chapter, checkpoint.id);
  expect(saved.plan.scope.previousStage, branch.head);
  final renewed = (await saved.prepareNext(token)).requests.single.preview;
  expect(renewed.request.jsonBody, preview.request.jsonBody);
  expect(saved.usedCalls, 0);
}

Future<void> _verifyPrivateStageSummary(
  _StageDisk disk,
  _Seed seed,
  BookWorkBranch branch,
  String summary,
) async {
  final store = disk.services.books.store;
  final stage = (await _stageSummaryEdition(
    disk,
    seed,
    branch,
  )).stageCheckpointsBefore(2).single;
  const password = 'adopted-summary-vault';
  expect(
    await BackupService(disk.services.db).export(),
    allOf(isNot(contains(summary)), isNot(contains(_stageCheckpointSummary))),
  );
  await store.vault.create(password);
  await store.moveToVault(seed.book);
  expect(
    await disk.services.db.rows(
      'SELECT key FROM app_meta WHERE instr(value, ?) > 0 OR instr(value, ?) > 0',
      [summary, _stageCheckpointSummary],
    ),
    isEmpty,
  );
  final reading = await _stageSummaryEdition(disk, seed, branch);
  expect((await reading.read(seed.chapter, disk.token)).stageSummary, summary);
  await _expectStageCheckpoint(reading, stage.revision, disk.token);
  store.vault.lock();
  expect(reading.visibleStageSummary(seed.chapter, summary), isNull);
  expect(reading.stageCheckpointsBefore(2), isEmpty);
  await expectLater(
    reading.readStageCheckpoint(stage.revision, 2, disk.token),
    throwsA(isA<ContentBlocked>()),
  );
  await expectLater(
    reading.read(seed.chapter, disk.token),
    throwsA(anyOf(isA<ContentBlocked>(), isA<VaultLockedException>())),
  );
  expect(await store.vault.unlock(password), isTrue);
  final reopened = await _stageSummaryEdition(disk, seed, branch);
  expect((await reopened.read(seed.chapter, disk.token)).stageSummary, summary);
  await _expectStageCheckpoint(reopened, stage.revision, disk.token);
}

Future<BookWorkReading> _stageSummaryEdition(
  _StageDisk disk,
  _Seed seed,
  BookWorkBranch branch,
) async {
  final variants = disk.variants(seed.book, seed.chapter);
  final source = await variants.openWorkVersion(
    branch.id,
    branch.head,
    disk.token,
  );
  return BookWorkReading.fromWork(
    variants: variants,
    branch: source.branch,
    revision: source.revision,
    edition: source.edition,
  );
}

Future<void> _verifyFilteredStageSummary({bool checkpointOnly = false}) async {
  final disk = await _StageDisk.open();
  const summary = '合成过滤样本中的标签是色情。';
  await disk.services.db.write('INSERT OR REPLACE INTO app_meta VALUES (?,?)', [
    installationAccessKey,
    upgradedInstallationAccess,
  ]);
  await disk.restart();
  await disk.services.settings.update({'filterAdult': false});
  if (!checkpointOnly) disk.summaryOverrides[1] = summary;
  final chapterSummary = checkpointOnly
      ? BookWorkStageFixture.summaries[1]!
      : summary;
  final seed = await disk.seed(requests: 1, single: true);
  final token = disk.token;
  await seed.run.execute(
    await seed.run.prepareNext(token),
    token,
    canDispatch: _allow,
  );
  final branch = await seed.run.adopt(
    {1},
    token,
    stageSummary: checkpointOnly ? summary : null,
  );
  final reading = await _stageSummaryEdition(disk, seed, branch);
  expect(
    (await reading.read(seed.chapter, token)).stageSummary,
    chapterSummary,
  );
  final original = File('${disk.root.path}/summary.zpwork');
  final variants = disk.variants(seed.book, seed.chapter);
  await withBookArchiveOutput(
    original,
    (output) => variants.backupWorkBranch(
      branch,
      token,
      visible: () => true,
      output: output,
    ),
  );
  final books = disk.services.books;
  final library = books.localBooks;
  final book = await library.restoreArchive(
    await library.previewArchive(original, token),
    token,
  );
  final work = await library.archivedWork(book, token.check);
  final recovered = BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: work,
    branch: work.primary,
    version: work.primary.history.length,
  );
  final chapter = recovered.chapters.first;
  expect((await recovered.read(chapter, token)).stageSummary, chapterSummary);
  await disk.services.settings.update({'filterAdult': true});
  final after = await recovered.read(chapter, token);
  expect(after.body, BookWorkStageFixture.drafts[1]);
  expect(after.stageSummary, checkpointOnly ? chapterSummary : isNull);
  expect(recovered.visibleStageSummary(chapter, summary), isNull);
  expect(recovered.stageCheckpointsBefore(2), isEmpty);
  if (checkpointOnly) {
    await _expectBlockedStageArchive(disk, token, variants, branch);
  }
  final repack = File('${disk.root.path}/filtered-summary.zpwork');
  await expectLater(
    withBookArchiveOutput(
      repack,
      (output) => library.backupRecoveredArchive(
        book,
        token,
        visible: () => true,
        output: output,
      ),
    ),
    throwsA(isA<ContentBlocked>()),
  );
  expect(await repack.exists(), isFalse);
}

Future<void> _expectBlockedStageArchive(
  _StageDisk disk,
  CancellationToken token,
  BookChapterVariants variants,
  BookWorkBranch branch,
) async {
  final file = File('${disk.root.path}/filtered-live-stage.zpwork');
  await expectLater(
    withBookArchiveOutput(
      file,
      (output) => variants.backupWorkBranch(
        branch,
        token,
        visible: () => true,
        output: output,
      ),
    ),
    throwsA(
      isA<ContentBlocked>().having(
        (error) => error.message,
        'message',
        '阶段汇总受内容规则限制',
      ),
    ),
  );
  expect(await file.exists(), isFalse);
}

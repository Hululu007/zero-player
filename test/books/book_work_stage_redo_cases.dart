part of 'book_work_stage_tasks_test.dart';

Future<void> _redoOnlyAffected() async {
  final disk = await _StageDisk.open();
  final seed = await disk.seed(requests: 3);
  await _executeStageWave(disk, seed.run);
  await _executeStageWave(disk, seed.run);
  const replacement = '乙在陌生人出现前已经到了码头😊。';
  await _replaceStageChapter(disk, seed.run.plan, 2, replacement);

  final review = await _prepareRedo(disk, seed, seed.id);
  expect(review.reused, 1);
  expect(review.affected, 2);
  expect(review.reasons, {
    1: isEmpty,
    2: ['章名或正文已变化', '所用设定或依据已变化'],
    3: ['所用设定或依据已变化', '所依赖的第 2 章需要重做'],
  });
  expect(await disk.tasks.list(seed.book, disk.token.check), hasLength(1));
  expect(disk.calls, hasLength(3));

  final cancelled = CancellationToken()..cancel();
  await expectLater(review.start(cancelled), throwsA(isA<RequestCancelled>()));
  expect(await disk.tasks.list(seed.book, disk.token.check), hasLength(1));
  await review.start(disk.token);
  final carried = (await disk.tasks.list(
    seed.book,
    disk.token.check,
  )).singleWhere((item) => item.redoFrom == seed.id);
  expect(carried.completed, {1});
  expect(carried.usedCalls, 0);
  expect(carried.usedCharacters, 0);
  expect(disk.calls, hasLength(3));

  await disk.restart();
  final redo = await disk.reopen(seed.book, seed.chapter, carried.id);
  await redo.restore(disk.token);
  expect(redo.draft(1)?.text, BookWorkStageFixture.drafts[1]);
  const updatedSummary = '乙先在码头等候';
  disk.summaryOverrides[2] = updatedSummary;
  final firstWave = await _executeStageWave(disk, redo);
  expect(firstWave.requests.single.chapter.number, 2);
  expect(
    workStageFixturePrompt(firstWave.requests.single.preview.request.jsonBody),
    contains(replacement),
  );
  final lastWave = await _executeStageWave(disk, redo);
  expect(lastWave.requests.single.chapter.number, 3);
  final revisedBody = workStageFixturePrompt(
    lastWave.requests.single.preview.request.jsonBody,
  );
  expect(revisedBody, contains(BookWorkStageFixture.summaries[1]!));
  expect(revisedBody, contains(updatedSummary));
  expect(revisedBody, isNot(contains(BookWorkStageFixture.summaries[2]!)));
  expect(redo.complete, isTrue);
  expect(redo.usedCalls, 2);
  expect(redo.usedCharacters, firstWave.characters + lastWave.characters);
  expect(disk.calls.skip(3).map((item) => item.chapter), [2, 3]);
  expect(disk.calls.map((item) => item.id).toSet(), hasLength(5));

  final original = await disk.reopen(seed.book, seed.chapter, seed.id);
  await original.restore(disk.token);
  expect(original.draft(2)?.summary, BookWorkStageFixture.summaries[2]);
  expect(original.usedCalls, 3);
  await _checkPrivateStage(disk, seed.book, carried.id, completed: {1, 2, 3});
  final unsealed = await disk.reopen(seed.book, seed.chapter, carried.id);
  await unsealed.restore(disk.token);
  expect(unsealed.complete, isTrue);
  expect(unsealed.draft(1)?.text, BookWorkStageFixture.drafts[1]);
  expect(disk.calls, hasLength(5));
}

Future<void> _redoWithoutRequests() async {
  final disk = await _StageDisk.open();
  final seed = await disk.seed(requests: 1, single: true);
  await _executeStageWave(disk, seed.run);
  final firstHead = await _replaceStageChapter(
    disk,
    seed.run.plan,
    4,
    '范围外的第一处修改。',
  );
  final stale = await _prepareRedo(disk, seed, seed.id);
  expect(stale.affected, 0);
  await _replaceStageChapter(disk, firstHead, 4, '范围外的第二处修改。');
  await expectLater(stale.start(disk.token), throwsFormatException);
  expect(await disk.tasks.list(seed.book, disk.token.check), hasLength(1));

  final revoked = await _prepareRedo(disk, seed, seed.id);
  final policy = disk.services.externalSharingPolicy;
  final target = seed.run.binding.target!;
  await policy.setConsent(target, false);
  await expectLater(revoked.start(disk.token), throwsFormatException);
  expect(await disk.tasks.list(seed.book, disk.token.check), hasLength(1));
  await policy.setConsent(target, true);

  final fresh = await _prepareRedo(disk, seed, seed.id);
  final first = await fresh.start(disk.token);
  final duplicate = await fresh.start(disk.token);
  await first.restore(disk.token);
  await duplicate.restore(disk.token);
  expect(first.complete, isTrue);
  expect(duplicate.complete, isTrue);
  expect(first.usedCalls, 0);
  final items = await disk.tasks.list(seed.book, disk.token.check);
  expect(items, hasLength(2));
  final carried = items.singleWhere((item) => item.redoFrom == seed.id);

  await _replaceStageChapter(disk, first.plan, 4, '范围外的第三处修改。');
  final second = await _prepareRedo(disk, seed, carried.id);
  expect(second.affected, 0);
  final run = await second.start(disk.token);
  await run.restore(disk.token);
  expect(run.complete, isTrue);
  expect(run.draft(1)?.text, BookWorkStageFixture.drafts[1]);
  expect(run.usedCalls, 0);
  expect(disk.calls, hasLength(1));

  final rows = await disk.services.db.rows(
    'SELECT value FROM app_meta WHERE key GLOB ?',
    ['books_assistant:${seed.book.id}:*'],
  );
  final links = rows
      .map((row) => jsonDecode(row['value'] as String))
      .whereType<Map>()
      .where((row) => row['status'] == 'linked')
      .toList();
  expect(links, hasLength(2));
  expect(links.map((row) => row['source']).toSet(), hasLength(1));
  expect(links.any((row) => row.containsKey('result')), isFalse);
}

Future<BookWorkStageWave> _executeStageWave(
  _StageDisk disk,
  BookWorkStageRun run,
) async {
  final wave = await run.prepareNext(disk.token);
  await run.execute(wave, disk.token, canDispatch: _allow);
  return wave;
}

Future<BookWorkStageRedo> _prepareRedo(
  _StageDisk disk,
  _Seed seed,
  String id,
) async {
  final saved = await disk.tasks.read(seed.book, id, disk.token.check);
  final original = await disk.reopen(seed.book, seed.chapter, id);
  final current = await openBookWorkStageTask(
    disk.variants(seed.book, seed.chapter),
    saved,
    limits: disk.assistant.budget,
    check: (_) {},
    token: disk.token,
    current: true,
  );
  return BookWorkStageRedo.prepare(original, current, disk.token);
}

Future<BookWorkStagePlan> _replaceStageChapter(
  _StageDisk disk,
  BookWorkStagePlan plan,
  int number,
  String replacement,
) async {
  final book = plan.reading.book;
  final chapter = plan.reading.chapters[number - 1];
  final body = (await plan.reading.read(chapter, disk.token)).body;
  final anchor = workDraftChapter(
    book.id,
    chapter.id,
    plan.reading.scope,
    body,
  ).anchor(chapter.id, 0, body.length);
  await disk
      .variants(book, chapter)
      .adoptWorkDraft(
        branchId: plan.branch.id,
        edition: plan.head,
        anchor: anchor,
        draft: replacement,
        token: disk.token,
      );
  final record = (await disk.tasks.list(book, disk.token.check)).first;
  return openBookWorkStageTask(
    disk.variants(book, plan.outline.chapter),
    record,
    limits: disk.assistant.budget,
    check: (_) {},
    token: disk.token,
    current: true,
  );
}

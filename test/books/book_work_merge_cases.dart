part of 'book_work_branches_test.dart';

void _registerWorkMergeTests() {
  test(
    'selective merges respect inherited edits, conflicting branches and rollback',
    _mergeSelectedChapters,
  );
  test(
    'merging a cached chapter pins only that proof and survives source removal',
    _mergeCachedChapter,
  );
  test(
    'story-only merges preserve evidence and cannot overwrite locked facts',
    _mergeStory,
  );
  test(
    'merge rejects stale previews and rolls back an interrupted multi-chapter write',
    _mergeAtomicity,
  );
  test(
    'incompatible chapter proofs cannot be silently replaced by a merge',
    _mergeForeignProof,
  );
  test(
    'a session proof is scoped to its branch head and pinned on the first story edit',
    _pinStorySupplement,
  );
}

Future<void> _pinStorySupplement() async {
  final fixture = await _WorkFixture.save(omit: {1});
  final token = fixture.token;
  final variants = fixture.variants(0);
  final branch = await _createDraftWork(fixture);
  final other = await variants.forkWorkBranch(
    source: branch,
    revision: branch.head!,
    name: '清晨',
    token: token,
  );
  final opened = await variants.openWorkVersion(branch.id, branch.head, token);
  final reading = BookWorkReading.fromWork(
    variants: variants,
    branch: branch,
    revision: opened.revision,
    edition: opened.edition,
  );
  final chapter = fixture.chapters[1];
  const body = '天亮后，客船已经离岸。';
  await fixture.saveText(1, body);
  await reading.includeForReading(
    chapter,
    token,
    allowDownload: () async => fail('cached chapter requested a download'),
  );
  expect((await reading.read(chapter, token)).body, body);
  final proof = reading.readingProof(chapter)!;
  final scope = BookChapterVariants(
    variants.books,
    variants.book,
    chapter,
    readingProof: proof,
  );
  Future<BookWorkBranch> save(BookWorkBranch target) =>
      scope.saveWorkStoryEntry(
        expected: target,
        token: token,
        chapterId: chapter.id,
        entryDigest: null,
        entry: const BookStoryEntry(
          kind: BookStoryEntryKind.fact,
          subject: '客船',
          property: '行程',
          content: '已经离岸',
        ),
      );
  await expectLater(fixture.export(branch), throwsFormatException);
  await expectLater(save(other), throwsFormatException);
  await expectLater(
    scope.reviewWorkDraft(
      branchId: other.id,
      edition: other.head!,
      anchor: _workDraftSelection(scope, other, body, body),
      draft: '客船还未离岸。',
      token: token,
    ),
    throwsFormatException,
  );
  await fixture.saveText(1, '傍晚，客船还在江心。');
  final latest = await save(branch);
  final saved = await variants.workEdition(branch.id, latest.head!, token);
  expect(saved.proofs?[chapter.id], proof.fingerprint);
  expect(saved.baseOnly, contains(chapter.id));
  expect(
    (await variants.workEdition(
      branch.id,
      branch.head!,
      token,
    )).proofs!.containsKey(chapter.id),
    isFalse,
  );
  expect(await fixture.export(latest), contains(body));
  await expectLater(
    scope.adoptWorkDraft(
      branchId: branch.id,
      edition: branch.head!,
      forkName: '旧版',
      anchor: _workDraftSelection(scope, branch, body, body),
      draft: '客船还未离岸。',
      token: token,
    ),
    throwsFormatException,
  );
}

Future<BookWorkBranch> _mergeEdit(
  _WorkFixture fixture,
  BookWorkBranch branch,
  int index,
  String before,
  String after,
) {
  final scope = fixture.variants(index);
  return _commitFixtureDraft(
    fixture,
    scope,
    branch,
    _workDraftSelection(scope, branch, before, before),
    after,
  );
}

Future<void> _mergeSelectedChapters() async {
  final fixture = await _WorkFixture.save();
  final variants = fixture.variants(0);
  final token = fixture.token;
  final root = await _createDraftWork(fixture);
  final target = await _mergeEdit(fixture, root, 0, '序幕的旧修订', '从西门出发');
  final fork = await variants.forkWorkBranch(
    source: target,
    revision: root.head!,
    name: '水路',
    token: token,
  );
  Future<List<BookWorkMergeItem>> preview(
    BookWorkBranch source,
    BookWorkBranch to,
  ) => variants.previewWorkMerge(source: source, target: to, token: token);
  expect(await preview(fork, target), isEmpty);
  final changed = await _mergeEdit(fixture, fork, 0, '序幕的旧修订', '清晨搭船');
  final source = await _mergeEdit(fixture, changed, 1, '第二章原文😊', '在城外相遇');
  final items = await preview(source, target);
  expect(items.map((item) => item.conflict), [true, false]);
  expect(items.first.blockedReason, isNull);
  expect(
    (await variants.readWorkChapter(items.first.current!, token)).modified,
    '从西门出发',
  );
  final blocks = await fixture.textBlocks();
  final merged = await variants.mergeWorkBranches(
    source: source,
    target: target,
    chapterIds: {fixture.chapters[1].id},
    token: token,
  );
  expect(await fixture.textBlocks(), blocks);
  expect(merged.count, target.count + 1);
  expect((await _fixtureDraftText(fixture, merged, 0)).modified, '从西门出发');
  expect((await _fixtureDraftText(fixture, merged, 1)).modified, '在城外相遇');
  expect((await _fixtureDraftText(fixture, source, 0)).modified, '清晨搭船');
  expect((await preview(source, merged)).single.conflict, isTrue);
  final later = await _mergeEdit(fixture, source, 1, '在城外相遇', '在汀桥相遇');
  expect((await preview(later, merged)).map((item) => item.conflict), [
    true,
    false,
  ]);
  final resolved = await variants.mergeWorkBranches(
    source: later,
    target: merged,
    chapterIds: {fixture.chapters.first.id},
    token: token,
  );
  final timeline = await variants.workTimeline(target.id, token);
  expect(
    timeline.map((item) => item.revision),
    await variants.workHistory(target.id, token),
  );
  expect(timeline.first.mergedFrom, '水路');
  expect(timeline.first.summary, '从西门出发 → 清晨搭船');
  expect(timeline[1].summary, contains('在城外相遇'));
  expect(
    (await variants.workTimeline(
      target.id,
      token,
      before: merged.head,
    )).first.revision.id,
    target.head,
  );
  final rolledBack = await variants.rollbackWorkBranch(
    expected: resolved,
    revision: target.head!,
    token: token,
  );
  expect((await preview(later, rolledBack)).map((item) => item.conflict), [
    true,
    false,
  ]);
  expect(
    (await variants.workTimeline(target.id, token)).first.revision.restoredFrom,
    target.head,
  );
  expect((await _fixtureDraftText(fixture, rolledBack, 0)).modified, '从西门出发');
}

Future<void> _mergeCachedChapter() async {
  final fixture = await _WorkFixture.save(omit: {1, 2});
  final token = fixture.token;
  final variants = fixture.variants(0);
  final target = await _createDraftWork(fixture);
  await fixture.saveText(1, '船靠岸了。');
  await fixture.saveText(2, '城门开了。');
  final chapter = await fixture.adopt(1, '船已靠岸，众人上了马车。');
  await fixture.recordFate(1, chapter, '船夫', '平安归家');
  final source = await fixture
      .variants(1)
      .addChapterToWorkBranch(
        chapterBranchId: chapter.id,
        chapterRevision: chapter.revisions.single,
        newName: '渡口',
        token: token,
      );
  final id = fixture.chapters[1].id;
  final merged = await variants.mergeWorkBranches(
    source: source,
    target: target,
    chapterIds: {id},
    token: token,
  );
  await variants.updateWorkBranch(
    expected: source,
    token: token,
    state: BookWorkBranchState.removed,
  );
  final edition = await variants.workEdition(merged.id, merged.head!, token);
  expect(edition.proofs!.keys, [fixture.chapters[0].id, id]);
  expect(
    (await variants.workEdition(target.id, target.head!, token)).proofs,
    hasLength(1),
  );
  expect(
    (await _fixtureDraftText(fixture, merged, 1)).modified,
    '船已靠岸，众人上了马车。',
  );
  final story = await variants.workStory(
    merged.id,
    merged.head!,
    token,
    firstChapterId: id,
    lastChapterId: id,
  );
  expect(story.notes.single.entry.content, '平安归家');
  expect(
    (await variants.workTimeline(merged.id, token)).first.mergedFrom,
    '其他分支',
  );
}

Future<void> _mergeStory() async {
  final fixture = await _WorkFixture.save();
  final variants = fixture.variants(0);
  final token = fixture.token;
  final root = await _createDraftWork(fixture);
  final fork = await variants.forkWorkBranch(
    source: root,
    revision: root.head!,
    name: '身份',
    token: token,
  );
  final id = fixture.chapters[0].id;
  final source = await variants.saveWorkStoryEntry(
    expected: fork,
    chapterId: id,
    entryDigest: null,
    token: token,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '远舟',
      property: '身份',
      content: '船夫',
      checked: true,
    ),
  );
  final item = (await variants.previewWorkMerge(
    source: source,
    target: root,
    token: token,
  )).single;
  expect(item.storyOnly, isTrue);
  expect(item.conflict, isFalse);
  final merged = await variants.mergeWorkBranches(
    source: source,
    target: root,
    chapterIds: {id},
    token: token,
  );
  final event = (await variants.workTimeline(root.id, token)).first;
  expect(event.storyOnly, isTrue);
  expect(event.summary, contains('远舟 · 身份 · 船夫'));
  final story = await variants.workStory(
    merged.id,
    merged.head!,
    token,
    firstChapterId: id,
    lastChapterId: id,
  );
  final entry = story.notes.single.entry;
  final locked = await variants.lockWorkStoryEntry(
    expected: merged,
    chapterId: id,
    id: entry.id,
    entryDigest: entry.digest,
    locked: true,
    token: token,
  );
  final changed = await _mergeEdit(fixture, source, 0, '序幕的旧修订', '远舟离开了故乡。');
  final blocked = (await variants.previewWorkMerge(
    source: changed,
    target: locked,
    token: token,
  )).single;
  expect(blocked.blockedReason, contains('锁定'));
  await expectLater(
    variants.mergeWorkBranches(
      source: changed,
      target: locked,
      chapterIds: {id},
      token: token,
    ),
    throwsFormatException,
  );
}

Future<void> _mergeAtomicity() async {
  final fixture = await _WorkFixture.save();
  final variants = fixture.variants(0);
  final token = fixture.token;
  final origin = await _createDraftWork(fixture);
  final source = await _mergeEdit(fixture, origin, 1, '第二章原文😊', '次日重逢。');
  final target = await variants.createWorkBranch('平行线', token);
  final ids = {fixture.chapters.first.id, fixture.chapters[1].id};
  Future<BookWorkBranch> merge(BookWorkBranch from, Set<String> chosen) =>
      variants.mergeWorkBranches(
        source: from,
        target: target,
        chapterIds: chosen,
        token: token,
      );
  await expectLater(merge(origin, ids), throwsFormatException);
  await expectLater(
    merge(source, {...ids, fixture.chapters.last.id}),
    throwsFormatException,
  );
  final db = fixture.services.db;
  final rows = await fixture.workHistoryRows();
  await db.customStatement('''
    CREATE TEMP TRIGGER reject_second_merge BEFORE INSERT ON app_meta
    WHEN NEW.key GLOB 'books_variants:*:work:merge:*'
      AND EXISTS(SELECT 1 FROM app_meta WHERE key GLOB 'books_variants:*:work:merge:*')
    BEGIN SELECT RAISE(ABORT, 'controlled merge failure'); END
  ''');
  try {
    await expectLater(
      merge(source, ids),
      throwsA(
        predicate<Object>(
          (e) => e.toString().contains('controlled merge failure'),
        ),
      ),
    );
  } finally {
    await db.customStatement('DROP TRIGGER reject_second_merge');
  }
  expect(await fixture.workHistoryRows(), rows);
  expect(await variants.workHistory(target.id, token), isEmpty);
  final merged = await merge(source, ids);
  expect(merged.count, 2);
  expect(
    await variants.previewWorkMerge(
      source: source,
      target: merged,
      token: token,
    ),
    isEmpty,
  );
  await expectLater(merge(source, ids), throwsFormatException);
}

Future<void> _mergeForeignProof() async {
  final fixture = await _WorkFixture.save();
  final token = fixture.token;
  final variants = fixture.variants(0);
  final target = await _createDraftWork(fixture);
  await fixture.saveText(1, '书源替换的章节');
  final chapter = await fixture.adopt(1, '替换后的改写');
  final source = await fixture
      .variants(1)
      .addChapterToWorkBranch(
        chapterBranchId: chapter.id,
        chapterRevision: chapter.revisions.single,
        token: token,
        newName: '另一版',
      );
  final item = (await variants.previewWorkMerge(
    source: source,
    target: target,
    token: token,
  )).single;
  expect(item.blockedReason, contains('底本'));
  await expectLater(
    variants.mergeWorkBranches(
      source: source,
      target: target,
      chapterIds: {fixture.chapters[1].id},
      token: token,
    ),
    throwsFormatException,
  );
  expect((await variants.workHistory(target.id, token)).single.id, target.head);
}

part of 'book_work_branches_test.dart';

void _registerWorkDraftAdoptionTests() {
  test(
    'the original preview maps a repeated selection and pins the first edition',
    _verifyOriginalWorkDraft,
  );
  test(
    'original adoption rejects a stale display and rolls back the first edition',
    _verifyOriginalWorkFailure,
  );
  test(
    'work draft patches preserve exact selections, pinned originals and offline history',
    _verifyWorkDraftHistory,
  );
  test(
    'work draft adoption retains locked evidence and invalidates its dependents',
    _verifyWorkDraftStory,
  );
  test(
    'work draft adoption rolls back writes and rejects a concurrent head',
    _verifyWorkDraftFailure,
  );
}

Future<void> _verifyOriginalWorkDraft() async {
  final fixture = await _WorkFixture.save(omit: {2});
  final variants = fixture.variants(1);
  final token = fixture.token;
  const mark = '重复😊';
  const heading = '第二章\n\n';
  const original = '$heading船头$mark。\n\n船尾$mark。';
  const modified = '$heading船头$mark。\n\n船尾灯亮。';
  await fixture.saveText(1, original);
  final reader = BookReadingSnapshotReader(fixture.services.books);
  final snapshot = await reader.readLocal(
    fixture.book,
    variants.chapter,
    token,
  );
  final from = original.lastIndexOf(mark);
  final anchor = snapshot.anchor(from, from + mark.length);
  expect(
    snapshot.blockNear(0, 12000, visibleFrom: heading.length).quote,
    '船头$mark。',
  );
  expect(
    snapshot.blockNear(from, 12000, visibleFrom: heading.length).quote,
    '船尾$mark。',
  );
  final short = snapshot.blockNear(from + 3, 5, visibleFrom: heading.length);
  final range = snapshot.locate(short);
  expect(short.quote.length, lessThanOrEqualTo(5));
  expect(versionTextBoundary(original, range.start), isTrue);
  expect(versionTextBoundary(original, range.end), isTrue);
  final review = await variants.reviewOriginalWorkDraft(
    anchor: anchor,
    draft: '灯亮',
    token: token,
  );
  expect((review.start, review.end), (from, from + mark.length));
  expect(review.original, original);
  expect(review.draft, modified);
  expect(await variants.branches(token), isEmpty);
  expect(await variants.workBranches(token), isEmpty);
  expect(await fixture.textBlocks(), 0);
  final work = await variants.adoptOriginalWorkDraft(
    anchor: anchor,
    draft: '灯亮',
    name: '船尾新版本',
    token: token,
    facts: const BookWorkDraftFactChanges(added: [_savedFate, _believedFate]),
  );
  expect(await fixture.textBlocks(), 1);
  final revision = (await variants.workHistory(work.id, token)).single;
  final chapterBranch = (await variants.branches(token)).single;
  final saved = await variants.read(
    branchId: chapterBranch.id,
    revision: chapterBranch.revisions.single,
    token: token,
  );
  expect(saved.original, original);
  expect(saved.modified, modified);
  final story = await variants.workStory(
    work.id,
    work.head!,
    token,
    firstChapterId: variants.chapter.id,
    lastChapterId: variants.chapter.id,
  );
  expect(story.notes, hasLength(2));
  for (final note in story.notes) {
    expect(note.review.checked, isTrue);
    expect(note.entry.activeChapters, (first: 2, last: null));
    expect(note.entry.revision, chapterBranch.revisions.single);
    expect(readStoryTextEvidence(note.entry.draftEvidence!, modified), '灯亮');
  }
  await fixture.saveText(1, '网站后续改稿。');
  final edition = await variants.workEdition(work.id, revision.id, token);
  final reading = BookWorkReading.fromWork(
    variants: variants,
    branch: work,
    revision: revision,
    edition: edition,
  );
  expect(edition.proofs?[variants.chapter.id], snapshot.proofFingerprint);
  expect(reading.canOpen(fixture.chapters[2]), isFalse);
  expect((await reading.read(variants.chapter, token)).body, modified);
}

Future<void> _verifyOriginalWorkFailure() async {
  final fixture = await _WorkFixture.save();
  final variants = fixture.variants(1);
  final token = fixture.token;
  final db = fixture.services.db;
  final reader = BookReadingSnapshotReader(variants.books);
  Future<VersionAnchor> selection() async {
    final snapshot = await reader.readLocal(
      variants.book,
      variants.chapter,
      token,
    );
    return snapshot.anchor(0, snapshot.body.length);
  }

  Future<BookWorkBranch> adopt(VersionAnchor anchor) =>
      variants.adoptOriginalWorkDraft(
        anchor: anchor,
        draft: '改写了这个场景。',
        name: '首次采用',
        token: token,
      );
  final old = await selection();
  await fixture.saveText(1, '${old.quote}网页加入了说明。');
  await expectLater(adopt(old), throwsFormatException);
  expect(await variants.branches(token), isEmpty);
  expect(await variants.workBranches(token), isEmpty);
  Future<List<Map<String, Object?>>> rows() => db.rows(
    'SELECT key FROM app_meta WHERE key GLOB ? ORDER BY key',
    ['books_variants:${variants.book.id}:*'],
  );
  final before = await rows();
  final current = await selection();
  await _expectOriginalAdoptionDiskFull(variants, current, token);
  expect(await rows(), before);
  await db.customStatement('''
    CREATE TEMP TRIGGER reject_original_work_index BEFORE INSERT ON app_meta
    WHEN NEW.key GLOB 'books_variants:*:work:index'
    BEGIN SELECT RAISE(ABORT, 'controlled original index failure'); END
  ''');
  try {
    await expectLater(
      adopt(current),
      throwsA(
        predicate<Object>(
          (error) =>
              error.toString().contains('controlled original index failure'),
        ),
      ),
    );
  } finally {
    await db.customStatement('DROP TRIGGER reject_original_work_index');
  }
  expect(await rows(), before);
  expect((await adopt(current)).count, 1);
  expect(await fixture.textBlocks(), 1);
}

Future<void> _expectOriginalAdoptionDiskFull(
  BookChapterVariants variants,
  VersionAnchor anchor,
  CancellationToken token,
) async {
  final db = variants.books.store.db;
  await db.customStatement('VACUUM');
  final pages =
      (await db.rows('PRAGMA page_count')).single['page_count'] as int;
  await db.rows('PRAGMA max_page_count = $pages');
  try {
    await expectLater(
      variants.adoptOriginalWorkDraft(
        anchor: anchor,
        draft: '试' * 11000,
        name: '空间不足的首版',
        token: token,
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('磁盘空间不足'),
        ),
      ),
    );
  } finally {
    await db.rows('PRAGMA max_page_count = ${pages + 512}');
  }
}

Future<void> _verifyWorkDraftHistory() async {
  const mark = '重复😊';
  const original = '船头$mark。\n\n船尾$mark。';
  const second = '船头$mark。\n\n船尾灯亮。';
  const third = '船头旗落。\n\n船尾灯亮。';
  final fixture = await _WorkFixture.save();
  await fixture.saveText(1, original);
  final initial = await _createDraftWork(fixture);
  final variants = fixture.variants(1);
  final selected = _workDraftSelection(variants, initial, original, mark);
  final blocks = await fixture.textBlocks();
  final history = await fixture.workHistoryRows();
  await fixture.saveText(1, '新下载的不同原文');
  final preview = await variants.reviewWorkDraft(
    branchId: initial.id,
    edition: initial.head!,
    anchor: selected,
    draft: '灯亮',
    token: fixture.token,
  );
  expect(preview.original, original);
  expect(preview.current, original);
  expect(preview.draft, second);
  expect(await fixture.textBlocks(), blocks);
  expect(await fixture.workHistoryRows(), history);

  final accepted = await _commitFixtureDraft(
    fixture,
    variants,
    initial,
    selected,
    '灯亮',
  );
  final nextSelection = _workDraftSelection(variants, accepted, second, mark);
  final continued = await _commitFixtureDraft(
    fixture,
    variants,
    accepted,
    nextSelection,
    '旗落',
  );
  await expectLater(
    _commitFixtureDraft(fixture, variants, initial, selected, '旧稿重试'),
    throwsFormatException,
  );
  expect(await fixture.textBlocks(), blocks + 2);
  expect(await fixture.workHistoryRows(), history + 2);
  final fork = await _commitFixtureDraft(
    fixture,
    variants,
    initial,
    selected,
    '月出',
    fork: '月色支线',
  );
  expect(fork.fork, (
    branch: initial.id,
    revision: initial.head!,
    number: initial.count,
  ));
  expect(await fixture.textBlocks(), blocks + 3);
  expect(await fixture.workHistoryRows(), history + 3);
  expect((await _fixtureDraftText(fixture, accepted, 1)).modified, second);
  final latest = await _fixtureDraftText(fixture, continued, 1);
  expect(latest.original, original);
  expect(latest.modified, third);
  expect(latest.sourceDigest, versionTextDigest(original));
  expect(
    (await _fixtureDraftText(fixture, fork, 1)).modified,
    '船头$mark。\n\n船尾月出。',
  );
  expect(
    (await BookReadingSnapshotReader(
      fixture.services.books,
    ).readLocal(fixture.book, fixture.chapters[1], fixture.token)).body,
    '新下载的不同原文',
  );
  await _restoreDraftHistory(fixture, continued, second, third);
}

Future<void> _restoreDraftHistory(
  _WorkFixture fixture,
  BookWorkBranch branch,
  String earlier,
  String latest,
) async {
  final package = await fixture.archive(branch, multiple: true);
  final destination = MobileAppFixture();
  await destination.initialize();
  addTearDown(destination.dispose);
  final books = destination.services.books;
  final library = books.localBooks;
  final token = fixture.token;
  final preview = await library.previewArchive(package, token);
  final book = await library.restoreArchive(preview, token);
  final archive = await library.archivedWork(book, token.check);
  final original = archive.primary;
  final versions = original.history.where(
    (change) => change.chapter == fixture.chapters[1].id,
  );
  expect(versions, hasLength(2));
  expect(
    await library.archivedText(
      book,
      archive,
      versions.first.modified,
      token.check,
    ),
    earlier,
  );
  expect(
    await library.archivedText(
      book,
      archive,
      versions.last.modified,
      token.check,
    ),
    latest,
  );
  expect(archive.branches.map((item) => item.name), contains('月色支线'));
}

Future<void> _verifyWorkDraftStory() async {
  final fixture = await _WorkFixture.save();
  final token = fixture.token;
  final first = fixture.variants(0);
  final legacy = await fixture.adopt(0, '序幕里，守门人还活着。');
  final revision = legacy.revisions.single;
  await fixture.recordFate(0, legacy, '守门人', '活着');
  final entry = (await first.storyEntries(
    branchId: legacy.id,
    revision: revision,
    token: token,
  )).single;
  await first.lockStoryEntry(
    branchId: legacy.id,
    revision: revision,
    token: token,
    id: entry.id,
    locked: true,
    expected: entry.digest,
  );
  final locked = (await first.storyEntries(
    branchId: legacy.id,
    revision: revision,
    token: token,
  )).single;
  final beginning = await _createDraftWork(fixture, legacy);
  final second = fixture.variants(1);
  final next = await fixture.adopt(1, '城门迎接归人。');
  await second.saveStoryEntry(
    branchId: next.id,
    revision: next.revisions.single,
    token: token,
    entry: BookStoryEntry(
      kind: BookStoryEntryKind.outline,
      subject: '入城',
      content: '守门人开门。',
      checked: true,
      dependencies: {locked.id: locked.digest},
    ),
  );
  final parent = await second.addChapterToWorkBranch(
    chapterBranchId: next.id,
    chapterRevision: next.revisions.single,
    token: token,
    existing: beginning,
  );
  Future<BookWorkStoryIndex> notes(BookWorkBranch branch) => first.workStory(
    branch.id,
    branch.head!,
    token,
    firstChapterId: fixture.chapters.first.id,
    lastChapterId: fixture.chapters[1].id,
  );
  expect(
    (await notes(parent)).notes.every((item) => item.review.checked),
    isTrue,
  );
  final selection = _workDraftSelection(first, parent, '序幕里，守门人还活着。', '还活着');
  await expectLater(
    first.adoptWorkDraft(
      branchId: parent.id,
      edition: parent.head!,
      anchor: selection,
      draft: '失踪了',
      token: token,
      facts: BookWorkDraftFactChanges(retired: {locked.id: locked.digest}),
    ),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('解锁'),
      ),
    ),
  );
  final accepted = await _commitFixtureDraft(
    fixture,
    first,
    parent,
    selection,
    '失踪了',
  );
  final review = (await notes(accepted)).notes;
  expect(review.first.entry.digest, locked.digest);
  expect(review.first.entry.locked, isTrue);
  expect(review.first.review.checked, isFalse);
  expect(review[1].review.dependencyNeedsReview, isTrue);
  expect(
    (await notes(parent)).notes.every((item) => item.review.checked),
    isTrue,
  );
  expect(
    (await _fixtureDraftText(fixture, accepted, 0)).modified,
    '序幕里，守门人失踪了。',
  );
}

Future<void> _verifyWorkDraftFailure() async {
  final fixture = await _WorkFixture.save();
  final initial = await _createDraftWork(fixture);
  final variants = fixture.variants(1);
  final selection = _workDraftSelection(variants, initial, '第二章原文😊', '原文😊');
  final db = fixture.services.db;
  await db.customStatement('VACUUM');
  final pages =
      (await db.rows('PRAGMA page_count')).single['page_count'] as int;
  await db.rows('PRAGMA max_page_count = $pages');
  final blocks = await fixture.textBlocks();
  final history = await fixture.workHistoryRows();
  try {
    await expectLater(
      _commitFixtureDraft(
        fixture,
        variants,
        initial,
        selection,
        '试' * 12000,
        fork: '未落盘分支',
      ),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('磁盘空间不足'),
        ),
      ),
    );
  } finally {
    await db.rows('PRAGMA max_page_count = ${pages + 512}');
  }
  expect(await variants.workBranches(fixture.token), [initial]);
  expect(await fixture.textBlocks(), blocks);
  expect(await fixture.workHistoryRows(), history);
  await _verifyWorkIndexFailure(fixture, variants, initial, selection);

  Future<BookWorkBranch?> compete(String draft) async {
    try {
      return await _commitFixtureDraft(
        fixture,
        variants,
        initial,
        selection,
        draft,
      );
    } on FormatException catch (error) {
      expect(error.message, contains('分支已更新'));
      return null;
    }
  }

  final completed = (await Future.wait([
    compete('第一份'),
    compete('第二份'),
  ])).nonNulls.single;
  expect(await fixture.textBlocks(), blocks + 1);
  expect(await fixture.workHistoryRows(), history + 1);
  expect(await variants.workBranches(fixture.token), [completed]);
}

Future<void> _verifyWorkIndexFailure(
  _WorkFixture fixture,
  BookChapterVariants variants,
  BookWorkBranch initial,
  VersionAnchor selection,
) async {
  final db = fixture.services.db;
  Future<List<Map<String, Object?>>> keys() => db.rows(
    'SELECT key FROM app_meta WHERE key GLOB ? ORDER BY key',
    ['books_variants:${fixture.book.id}:*'],
  );
  final before = await keys();
  await db.customStatement('''
    CREATE TEMP TRIGGER reject_work_draft_index BEFORE INSERT ON app_meta
    WHEN NEW.key GLOB 'books_variants:*:work:index'
    BEGIN SELECT RAISE(ABORT, 'controlled work index failure'); END
  ''');
  try {
    await expectLater(
      variants.adoptWorkDraft(
        branchId: initial.id,
        edition: initial.head!,
        anchor: selection,
        draft: '写入索引前的稿件',
        token: fixture.token,
        forkName: '写入失败分支',
        facts: const BookWorkDraftFactChanges(added: [_savedFate]),
      ),
      throwsA(
        predicate<Object>((error) {
          return error.toString().contains('controlled work index failure');
        }),
      ),
    );
  } finally {
    await db.customStatement('DROP TRIGGER reject_work_draft_index');
  }
  expect(await keys(), before);
  expect(await variants.workBranches(fixture.token), [initial]);
}

Future<BookWorkBranch> _createDraftWork(
  _WorkFixture fixture, [
  BookChapterBranch? existing,
]) async {
  final origin = existing ?? await fixture.adopt(0, '序幕的旧修订');
  return fixture
      .variants(0)
      .addChapterToWorkBranch(
        chapterBranchId: origin.id,
        chapterRevision: origin.revisions.single,
        token: fixture.token,
        newName: '主线',
      );
}

VersionAnchor _workDraftSelection(
  BookChapterVariants variants,
  BookWorkBranch branch,
  String body,
  String quote,
) {
  final start = body.lastIndexOf(quote);
  return workDraftChapter(
    variants.book.id,
    variants.chapter.id,
    liveWorkReadingScope(branch.id, branch.head!),
    body,
  ).anchor(variants.chapter.id, start, start + quote.length);
}

Future<BookWorkBranch> _commitFixtureDraft(
  _WorkFixture fixture,
  BookChapterVariants variants,
  BookWorkBranch branch,
  VersionAnchor selection,
  String draft, {
  String? fork,
}) => variants.adoptWorkDraft(
  branchId: branch.id,
  edition: branch.head!,
  anchor: selection,
  draft: draft,
  token: fixture.token,
  forkName: fork,
);

Future<BookChapterRevision> _fixtureDraftText(
  _WorkFixture fixture,
  BookWorkBranch branch,
  int chapter,
) async {
  final variants = fixture.variants(chapter);
  final changes = await variants.workChapters(
    branch.id,
    branch.head!,
    fixture.token,
  );
  return variants.readWorkChapter(
    changes.singleWhere((item) => item.chapter.id == variants.chapter.id),
    fixture.token,
  );
}

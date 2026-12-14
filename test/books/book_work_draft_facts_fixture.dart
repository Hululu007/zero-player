part of 'book_work_branches_test.dart';

const _savedFate = BookStoryEntry(
  kind: BookStoryEntryKind.fact,
  subject: '甲',
  property: '生死',
  content: '活着',
  checked: true,
);
const _believedFate = BookStoryEntry(
  kind: BookStoryEntryKind.fact,
  subject: '甲',
  property: '生死',
  perspective: '乙',
  content: '已死',
  checked: true,
);

Future<void> _verifyWorkDraftFactChanges() async {
  final fixture = await _WorkFixture.save();
  final token = fixture.token;
  final first = fixture.variants(0);
  final original = await fixture.adopt(0, '序幕里，甲已经死去。');
  await first.saveStoryEntry(
    branchId: original.id,
    revision: original.revisions.single,
    token: token,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '甲',
      property: '生死',
      content: '已死',
      checked: true,
    ),
  );
  final before = (await first.storyEntries(
    branchId: original.id,
    revision: original.revisions.single,
    token: token,
  )).single;
  final beginning = await _createDraftWork(fixture, original);
  final next = await _addFateDependent(fixture, beginning, before);
  final anchor = _workDraftSelection(first, next, '序幕里，甲已经死去。', '已经死去');
  const replacement = '获救生还😊';
  final preview = await first.reviewWorkDraft(
    branchId: next.id,
    edition: next.head!,
    anchor: anchor,
    draft: replacement,
    token: token,
  );
  expect(preview.facts.current.map((entry) => entry.digest), [before.digest]);
  final changes = BookWorkDraftFactChanges(
    added: const [_savedFate, _believedFate],
    retired: {before.id: before.digest},
    catalogDigest: preview.facts.catalogDigest,
  );
  expect(
    preview.facts
        .review(
          const BookWorkDraftFactChanges(added: [_savedFate, _believedFate]),
        )
        .map((item) => item.conflicting),
    [true, false],
  );
  expect(preview.facts.review(changes).every((item) => item.checked), isTrue);

  Future<BookWorkBranch> adopt(BookWorkDraftFactChanges facts) =>
      first.adoptWorkDraft(
        branchId: next.id,
        edition: next.head!,
        anchor: anchor,
        draft: replacement,
        token: token,
        facts: facts,
      );
  final keys = await fixture.workHistoryRows();
  await expectLater(
    adopt(
      BookWorkDraftFactChanges(
        added: const [_savedFate],
        catalogDigest: 'outdated',
      ),
    ),
    throwsFormatException,
  );
  await expectLater(
    adopt(
      BookWorkDraftFactChanges(
        retired: {before.id: versionTextDigest('changed')},
      ),
    ),
    throwsFormatException,
  );
  expect(await fixture.workHistoryRows(), keys);
  final accepted = await adopt(changes);
  final oldNotes = (await first.workStory(
    next.id,
    next.head!,
    token,
    firstChapterId: fixture.chapters.first.id,
    lastChapterId: fixture.chapters[1].id,
  )).notes;
  expect(oldNotes.first.entry.digest, before.digest);
  expect(oldNotes.every((note) => note.review.checked), isTrue);
  await _verifyAdoptedDraftFacts(fixture, accepted, before.id, replacement);
}

Future<void> _verifyAdoptedDraftFacts(
  _WorkFixture fixture,
  BookWorkBranch accepted,
  String retiredId,
  String replacement,
) async {
  final first = fixture.variants(0);
  final notes = (await first.workStory(
    accepted.id,
    accepted.head!,
    fixture.token,
    firstChapterId: fixture.chapters.first.id,
    lastChapterId: fixture.chapters[1].id,
  )).notes;
  expect(notes, hasLength(4));
  final retired = notes.singleWhere((note) => note.entry.id == retiredId);
  expect(retired.entry.retiredFrom, 1);
  expect(retired.entry.activeAt(1), isFalse);
  expect(retired.review.conflicting, isFalse);
  expect(notes.last.review.dependencyNeedsReview, isTrue);
  final adopted = (await _fixtureDraftText(fixture, accepted, 0)).modified;
  expect(adopted, '序幕里，甲获救生还😊。');
  for (final note in notes.where(
    (note) => note.chapter.id == first.chapter.id,
  )) {
    expect(note.review.checked, isTrue);
    expect(
      readStoryTextEvidence(note.entry.draftEvidence!, adopted),
      replacement,
    );
  }
  await _restoreDraftFactChanges(fixture, accepted, notes);
}

Future<BookWorkBranch> _addFateDependent(
  _WorkFixture fixture,
  BookWorkBranch branch,
  BookStoryEntry fate,
) async {
  final edited = await fixture.adopt(1, '众人据此准备交接。');
  final variants = fixture.variants(1);
  await variants.saveStoryEntry(
    branchId: edited.id,
    revision: edited.revisions.single,
    token: fixture.token,
    entry: BookStoryEntry(
      kind: BookStoryEntryKind.outline,
      subject: '交接计划',
      content: '原本无人继承。',
      checked: true,
      dependencies: {fate.id: fate.digest},
    ),
  );
  return variants.addChapterToWorkBranch(
    chapterBranchId: edited.id,
    chapterRevision: edited.revisions.single,
    token: fixture.token,
    existing: branch,
  );
}

Future<void> _restoreDraftFactChanges(
  _WorkFixture fixture,
  BookWorkBranch branch,
  List<BookWorkStoryNote> expected,
) async {
  final package = await fixture.archive(branch);
  final header = await package.open();
  try {
    expect((await header.read(9)).last, 12);
  } finally {
    await header.close();
  }
  final destination = MobileAppFixture();
  await destination.initialize();
  addTearDown(destination.dispose);
  final books = destination.services.books;
  final library = books.localBooks;
  final token = fixture.token;
  final preview = await library.previewArchive(package, token);
  final book = await library.restoreArchive(preview, token);
  final archive = await library.archivedWork(book, token.check);
  final work = BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: archive,
    branch: archive.primary,
    version: archive.primary.history.length,
  );
  final notes = BookWorkArchive.changesAt(
    archive.primary,
    archive.primary.history.length,
  ).values.expand((item) => item.notes);
  expect(
    notes.map((entry) => entry.toJson()),
    unorderedEquals(expected.map((note) => note.entry.toJson())),
  );
  final context = await work.trialContext(1, 2, token);
  expect(
    context.facts.map((fact) => fact.note.entry.perspective),
    unorderedEquals(['', '乙']),
  );
  expect(context.facts.every((fact) => fact.note.review.checked), isTrue);
}

part of 'book_work_branches_test.dart';

const _guardEntity = '北门的阿青';
const _guardAlive = '北门守卫生还';
const _guardDead = '叙述者确认守卫死亡';
const _ferrymanDead = '河口船工死亡';
const _messengerBelieves = '信使仍以为守卫死亡';
const _past = '旧日回忆中守卫下落不明';
const _seal = '印信由继承人保管';
const _signal = '警钟仍依印信确认来客';
const _futureEffect = '月台信号只在尾章生效';

Future<void> _verifyScopedStoryIdentity() async {
  final fixture = await _WorkFixture.save();
  final variants = fixture.variants(0);
  final token = fixture.token;
  final first = await fixture.adopt(0, '救人现场');
  final second = await fixture.adopt(1, '葬礼与回忆');
  var branch = await variants.addChapterToWorkBranch(
    chapterBranchId: first.id,
    chapterRevision: first.revisions.single,
    token: token,
    newName: '阿青生还',
  );
  branch = await fixture
      .variants(1)
      .addChapterToWorkBranch(
        chapterBranchId: second.id,
        chapterRevision: second.revisions.single,
        token: token,
        existing: branch,
      );
  Future<BookWorkStoryIndex> until(int last, {BookWorkBranch? version}) {
    final current = version ?? branch;
    return variants.workStory(
      current.id,
      current.head!,
      token,
      firstChapterId: fixture.chapters.first.id,
      lastChapterId: fixture.chapters[last - 1].id,
    );
  }

  Future<void> record(
    int chapter,
    BookStoryEntry entry, {
    bool lock = false,
  }) async {
    final chapterId = fixture.chapters[chapter - 1].id;
    branch = await variants.saveWorkStoryEntry(
      expected: branch,
      chapterId: chapterId,
      entry: entry,
      entryDigest: null,
      token: token,
    );
    if (lock) {
      final saved = _storyNote(await until(3), entry.content).entry;
      branch = await variants.lockWorkStoryEntry(
        expected: branch,
        chapterId: chapterId,
        id: saved.id,
        entryDigest: saved.digest,
        locked: true,
        token: token,
      );
    }
  }

  await record(1, _guardFate('阿青', _guardAlive, aliases: ['守门人']), lock: true);
  final fate = _storyNote(await until(2), _guardAlive).entry;
  await record(1, _sealNote(fate));
  await record(1, _signalOutline(_storyNote(await until(2), _seal).entry));
  await record(
    1,
    const BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '月台',
      property: '信号',
      content: _futureEffect,
      checked: true,
      activeChapters: (first: 3, last: null),
    ),
  );
  for (final fact in _laterIdentityFacts()) {
    await record(2, fact);
  }
  final beforeConflict = branch;
  _expectKnownStory(await until(1), await until(2), await until(3));
  final third = await fixture.adopt(2, '迟来的全知叙述');
  branch = await fixture
      .variants(2)
      .addChapterToWorkBranch(
        chapterBranchId: third.id,
        chapterRevision: third.revisions.single,
        token: token,
        existing: branch,
      );
  await record(3, _guardFate('无名救援者', _guardDead), lock: true);
  _expectReviewedStory(await until(2), await until(3));
  expect(
    (await until(
      2,
      version: beforeConflict,
    )).notes.every((note) => note.review.checked),
    isTrue,
  );
  await _restoreStoryIdentities(fixture, branch);
}

BookStoryEntry _guardFate(
  String subject,
  String content, {
  String perspective = '',
  List<String> aliases = const [],
  StoryChapterWindow window = (first: 2, last: null),
}) => BookStoryEntry(
  kind: BookStoryEntryKind.fact,
  subject: subject,
  entity: _guardEntity,
  property: '存亡',
  content: content,
  perspective: perspective,
  aliases: aliases,
  checked: true,
  activeChapters: window,
);

List<BookStoryEntry> _laterIdentityFacts() => [
  _guardFate('守门人', _messengerBelieves, perspective: '信使以为'),
  _guardFate('守门人', _past, window: (first: 1, last: 1)),
  const BookStoryEntry(
    kind: BookStoryEntryKind.fact,
    subject: '阿青',
    entity: '河口的阿青',
    property: '存亡',
    content: _ferrymanDead,
    checked: true,
    activeChapters: (first: 2, last: null),
  ),
];

BookStoryEntry _sealNote(BookStoryEntry cause) => BookStoryEntry(
  kind: BookStoryEntryKind.fact,
  subject: '印信',
  property: '归属',
  content: _seal,
  checked: true,
  dependencies: {cause.id: cause.digest},
);

BookStoryEntry _signalOutline(BookStoryEntry cause) => BookStoryEntry(
  kind: BookStoryEntryKind.outline,
  subject: '无名来客',
  content: _signal,
  checked: true,
  dependencies: {cause.id: cause.digest},
);

BookWorkStoryNote _storyNote(BookWorkStoryIndex index, String content) =>
    index.notes.singleWhere((note) => note.entry.content == content);

void _expectKnownStory(
  BookWorkStoryIndex beforeReveal,
  BookWorkStoryIndex known,
  BookWorkStoryIndex expanded,
) {
  expect(beforeReveal.notes.map((note) => note.entry.content).toSet(), {
    _seal,
    _signal,
  });
  expect(beforeReveal.notes.every((note) => !note.review.checked), isTrue);
  expect(known.notes.map((note) => note.entry.content).toSet(), {
    _guardAlive,
    _seal,
    _signal,
    _messengerBelieves,
    _past,
    _ferrymanDead,
  });
  expect(known.notes.every((note) => note.review.checked), isTrue);
  expect(expanded.withoutNotes, 1);
  expect(_storyNote(expanded, _futureEffect).review.checked, isTrue);
}

void _expectReviewedStory(
  BookWorkStoryIndex known,
  BookWorkStoryIndex expanded,
) {
  expect(
    known.notes.map((note) => note.entry.content),
    isNot(contains(_guardDead)),
  );
  expect(known.notes.every((note) => note.review.checked), isTrue);
  expect(
    expanded.notes
        .where((note) => note.review.conflicting)
        .map((note) => note.entry.content)
        .toSet(),
    {_guardAlive, _guardDead},
  );
  for (final value in [_guardAlive, _guardDead]) {
    final note = _storyNote(expanded, value);
    expect(note.entry.locked, isTrue);
    expect(note.review.checked, isFalse);
  }
  for (final value in [_seal, _signal]) {
    expect(_storyNote(expanded, value).review.dependencyNeedsReview, isTrue);
  }
  for (final value in [_messengerBelieves, _past, _ferrymanDead]) {
    expect(_storyNote(expanded, value).review.checked, isTrue);
  }
}

Future<void> _restoreStoryIdentities(
  _WorkFixture source,
  BookWorkBranch branch,
) async {
  final archive = await source.archive(branch);
  await source.services.close();
  final destination = MobileAppFixture();
  await destination.initialize();
  addTearDown(destination.dispose);
  final library = destination.services.books.localBooks;
  final token = CancellationToken();
  final preview = await library.previewArchive(archive, token);
  final book = await library.restoreArchive(preview, token);
  final restored = await library.archivedWork(book, token.check);
  final first = restored.primary.history.first;
  final recorded = restored.primary.history.expand((change) => change.notes);
  expect(first.notes, isEmpty);
  final alive = recorded.firstWhere(
    (entry) => entry.content == _guardAlive && entry.locked,
  );
  expect(alive.entity, _guardEntity);
  expect(alive.aliases, ['守门人']);
  expect(
    recorded.firstWhere((entry) => entry.content == _ferrymanDead).entity,
    '河口的阿青',
  );
  expect(
    recorded
        .firstWhere((entry) => entry.content == _guardDead && entry.locked)
        .entity,
    _guardEntity,
  );
  expect(recorded.firstWhere((entry) => entry.content == _seal).dependencies, {
    alive.id: alive.digest,
  });
}

void _verifyAmbiguousStoryIdentity() {
  final revision = '0' * 64;
  final legacy = const BookStoryEntry(
    kind: BookStoryEntryKind.fact,
    subject: '阿青',
    aliases: ['守门人'],
    property: '存亡',
    content: '死亡',
    checked: true,
  ).identify('1' * 64, revision);
  final identified = _guardFate(
    '守门人',
    _guardAlive,
  ).identify('2' * 64, revision);
  final dependent = _sealNote(identified).identify('3' * 64, revision);
  final entries = [legacy, identified, dependent];
  final review = reviewBookStory(
    entries.map((entry) => (entry: entry, revision: revision)),
  );
  for (final entry in [legacy, identified]) {
    expect(review[entry.id]!.identityNeedsReview, isTrue);
    expect(review[entry.id]!.conflicting, isFalse);
    expect(review[entry.id]!.checked, isFalse);
  }
  expect(review[dependent.id]!.dependencyNeedsReview, isTrue);
  expect(legacy.toJson(), isNot(contains('entity')));
  expect(BookStoryEntry.fromJson(legacy.toJson()).digest, legacy.digest);
  expect(
    BookStoryEntry.fromJson(identified.toJson()).digest,
    identified.digest,
  );
  expect(
    () => BookStoryEntry.fromJson({...identified.toJson(), 'entity': ' '}),
    throwsFormatException,
  );
}

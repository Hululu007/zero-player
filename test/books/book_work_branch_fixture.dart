part of 'book_work_branches_test.dart';

Future<void> _verifyHistoricalSearchBatch() async {
  final fixture = await _WorkFixture.save(omit: {2});
  final variants = fixture.variants(0);
  final draft = await fixture.adopt(0, '采用的第一章🙂');
  final branch = await variants.addChapterToWorkBranch(
    chapterBranchId: draft.id,
    chapterRevision: draft.revisions.single,
    token: fixture.token,
    newName: '固定正文分支',
  );
  final pinned = await variants.openWorkVersion(
    branch.id,
    branch.head,
    fixture.token,
  );
  final reading = BookWorkReading.fromWork(
    variants: variants,
    branch: pinned.branch,
    revision: pinned.revision,
    edition: pinned.edition,
  );
  await fixture.saveText(1, '后来下载的第二章。');
  await fixture.saveText(2, '分支建立后下载的第三章。');
  final collected = <String?>[];
  await reading.visitPublicSearchBatch(fixture.chapters, fixture.token, () {}, (
    index,
    body,
  ) {
    expect(index, collected.length);
    collected.add(body);
  });
  expect(collected, ['采用的第一章🙂', '第二章原文😊', null]);

  final books = fixture.services.books;
  final visits = <int>[];
  await expectLater(
    reading.visitPublicSearchBatch(fixture.chapters, fixture.token, () {}, (
      index,
      _,
    ) {
      visits.add(index);
      books.setActiveKinds({});
      books.setActiveKinds({BookKind.text});
    }),
    throwsA(isA<ContentBlocked>()),
  );
  expect(visits, [0]);

  await variants.updateWorkBranch(
    expected: branch,
    token: fixture.token,
    state: BookWorkBranchState.removed,
  );
  await expectLater(
    reading.visitPublicSearchBatch(
      fixture.chapters,
      fixture.token,
      () {},
      (_, _) => fail('removed history reached the search visitor'),
    ),
    throwsFormatException,
  );
}

Future<void> _verifyRestoredMissingChapters(
  _WorkFixture source,
  BookWorkBranch branch,
) async {
  final file = await source.archive(branch, multiple: false);
  await source.services.close();
  final fixture = MobileAppFixture();
  await fixture.initialize();
  addTearDown(fixture.dispose);
  final books = fixture.services.books;
  final library = books.localBooks;
  final token = CancellationToken();
  final preview = await library.previewArchive(file, token);
  final book = await library.restoreArchive(preview, token);
  final work = await library.archivedWork(book, token.check);
  final earlier = work.history.first.id;
  final missing = source.chapters[1].id;
  expect(work.missingOriginals, {
    earlier: {missing},
  });
  expect(
    () => BookWorkArchive.fromJson({
      ...work.toJson(),
      'missingOriginals': {
        'catalogs': [
          ['0' * 64],
        ],
        'versions': {earlier: 0},
      },
    }),
    throwsFormatException,
  );

  BookWorkReading select(
    BookWorkArchive work,
    ArchivedWorkBranch branch,
    int version,
  ) => BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: work,
    branch: branch,
    version: version,
  );
  final history = select(work, work.primary, 1);
  final current = select(work, work.primary, 2);
  expect(history.canOpen(history.chapters[1]), isFalse);
  await expectLater(
    history.read(history.chapters[1], token),
    throwsFormatException,
  );
  expect((await current.read(current.chapters[1], token)).body, '补齐的第二章');
  await expectLater(
    _exportWorkArchive(fixture.directory, 'incomplete.txt', (
      destination,
    ) async {
      await history.exportPinned(
        BookTextExportFormat.plainText,
        token,
        visible: () => true,
        output: destination,
      );
    }),
    throwsFormatException,
  );
  final original = (await history.read(history.chapters.first, token)).body;
  final edited = await library.adoptArchivedChapter(
    book: book,
    source: work.primary,
    version: 1,
    chapterId: history.chapters.first.uri.fragment,
    forkName: '从缺章版分出',
    original: original,
    modified: '只继续已有章节',
    active: token.check,
    verifyDisplay: () async {},
  );
  final fork = select(edited.work, edited.branch, 2);
  expect(fork.canOpen(fork.chapters[1]), isFalse);
  expect((await fork.read(fork.chapters.first, token)).body, '只继续已有章节');
}

Future<void> _verifyStoryChapterWindows() async {
  final fixture = await _WorkFixture.save();
  final token = fixture.token;
  final variants = fixture.variants(0);
  BookWorkBranch? branch;
  for (final index in [0, 1]) {
    final draft = await fixture.adopt(index, '事实证据 ${index + 1}');
    branch = await fixture
        .variants(index)
        .addChapterToWorkBranch(
          chapterBranchId: draft.id,
          chapterRevision: draft.revisions.single,
          token: token,
          existing: branch,
          newName: branch == null ? '事实发生顺序' : null,
        );
  }
  Future<BookWorkBranch> record(
    BookWorkBranch before,
    int evidence,
    String value,
    StoryChapterWindow window,
  ) => variants.saveWorkStoryEntry(
    expected: before,
    chapterId: fixture.chapters[evidence].id,
    entry: BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: evidence == 0 ? '铜钥匙' : '钥匙',
      aliases: evidence == 0 ? ['钥匙'] : [],
      property: '存放处',
      content: value,
      checked: true,
      activeChapters: window,
    ),
    entryDigest: null,
    token: token,
  );
  final beginning = await record(branch!, 0, '桌上', (first: 1, last: 1));
  final second = await record(beginning, 1, '锁在柜里', (first: 2, last: null));
  final future = await record(second, 0, '已经遗失', (first: 3, last: 3));
  Future<BookWorkStoryIndex> reading(int until) => variants.workStory(
    future.id,
    future.head!,
    token,
    firstChapterId: fixture.chapters.first.id,
    lastChapterId: fixture.chapters[until].id,
  );
  final early = await reading(1);
  expect(early.notes.map((item) => item.entry.content), ['桌上', '锁在柜里']);
  expect(
    early.notes.every(
      (item) => item.review.checked && !item.review.conflicting,
    ),
    isTrue,
  );
  final later = await reading(2);
  expect(
    later.notes
        .where((item) => item.review.conflicting)
        .map((item) => item.entry.content)
        .toSet(),
    {'锁在柜里', '已经遗失'},
  );
  final ended = later.notes
      .singleWhere((item) => item.entry.content == '桌上')
      .entry;
  expect(BookStoryEntry.fromJson(ended.toJson()).activeChapters, (
    first: 1,
    last: 1,
  ));
  expect(
    () => BookStoryEntry.fromJson({
      ...ended.toJson(),
      'activeChapters': [2, 1],
    }),
    throwsFormatException,
  );
}

Future<({File file, String chapter, ReadingMark mark, String scope})>
_readingRecordArchive() async {
  final source = await _WorkFixture.save();
  final versions = source.variants(0);
  final first = await source.adopt(0, '保留第一版');
  final beginning = await versions.addChapterToWorkBranch(
    chapterBranchId: first.id,
    chapterRevision: first.revisions.single,
    token: source.token,
    newName: '保留阅读记录',
  );
  final edit = await source.adopt(0, '第二版单独记录', replacing: first);
  final current = await versions.addChapterToWorkBranch(
    chapterBranchId: edit.id,
    chapterRevision: edit.revisions.last,
    token: source.token,
    existing: beginning,
  );
  final scope = liveWorkReadingScope(beginning.id, beginning.head!);
  final chapter = source.chapters[1];
  final sourceStore = source.services.books.store;
  await sourceStore.saveReadingPosition(
    source.book,
    chapter,
    .42,
    4,
    editionScope: scope,
  );
  await sourceStore.addAnnotation(source.book, {
    'id': 'old-note',
    'chapter': chapter.id,
    'title': chapter.title,
    'position': .42,
    'offset': 4,
    'quote': '第二章原文😊',
    'note': '仅第一版备忘',
  }, editionScope: scope);
  const display = '第二章\n\n重复😊。重复😊。';
  const quote = '重复😊';
  final start = display.lastIndexOf(quote);
  final mark = ReadingMark(
    digest: readingMarkDigest(display, chapter.id, scope: scope),
    section: 1,
    range: (start: start, end: start + quote.length),
    quote: quote,
    style: ReadingMarkStyle.wave,
    color: 2,
    bookmark: true,
  );
  await ReadingMarksStore(
    sourceStore,
    source.book,
    () => true,
    editionScope: scope,
  ).save(mark);
  final file = await source.archive(current, multiple: false);
  await source.services.close();
  return (file: file, chapter: chapter.id, mark: mark, scope: scope);
}

Future<void> _verifyArchivedReadingRecords() async {
  final source = await _readingRecordArchive();
  final fixture = MobileAppFixture();
  await fixture.initialize();
  addTearDown(fixture.dispose);
  final books = fixture.services.books;
  final library = books.localBooks;
  final token = CancellationToken();
  final preview = await library.previewArchive(source.file, token);
  final record = preview.work.reading.single;
  expect(record.version, 1);
  expect(record.position?['chapter'], source.chapter);
  final archivedMark = record.marks.single;
  expect(archivedMark.range, source.mark.range);
  expect(archivedMark.editionOrigin, (
    scope: source.scope,
    chapter: source.chapter,
  ));
  _verifyReadingRecordFormat(preview.work, source.mark);
  final book = await library.restoreArchive(preview, token);
  final oldScope = restoredWorkReadingScope(book, record.branch, 1);
  final currentScope = restoredWorkReadingScope(book, record.branch, 2);
  final target = library.archiveChapter(book, preview.work.chapters[1]);
  final store = books.store;
  expect(await store.editionPosition(book, oldScope), (
    chapterId: target.id,
    fraction: .42,
    offset: 4,
  ));
  expect((await store.annotations(book, editionScope: oldScope)).single, {
    'id': 'old-note',
    'chapter': target.id,
    'title': target.title,
    'position': .42,
    'offset': 4,
    'quote': '第二章原文😊',
    'note': '仅第一版备忘',
  });
  expect(await store.annotations(book), isEmpty);
  expect(await store.annotations(book, editionScope: currentScope), isEmpty);
  expect(await store.editionPosition(book, currentScope), isNull);
  final marks = ReadingMarksStore(
    store,
    book,
    () => true,
    editionScope: oldScope,
  );
  expect((await marks.load()).single.toJson(), archivedMark.toJson());
  expect(
    await ReadingMarksStore(
      store,
      book,
      () => true,
      editionScope: currentScope,
    ).load(),
    isEmpty,
  );
  final revisedMark = (await marks.load()).single.copyWith(color: 4);
  await marks.save(revisedMark);
  await store.saveReadingPosition(book, target, .65, 8, editionScope: oldScope);
  expect((await library.restoreArchive(preview, token)).id, book.id);
  expect((await store.editionPosition(book, oldScope))?.fraction, .65);
  expect((await marks.load()).single.toJson(), revisedMark.toJson());
  final refreshed = await _exportWorkArchive(
    fixture.directory,
    'reading.zpwork',
    (output) => library.backupRecoveredArchive(
      book,
      token,
      visible: () => true,
      output: output,
    ),
  );
  final second = await library.previewArchive(refreshed, token);
  expect(second.work.reading.single.position?['fraction'], .65);
  expect(second.work.reading.single.notes.single['note'], '仅第一版备忘');
  final secondBook = await library.restoreArchive(second, token);
  expect(secondBook.id, isNot(book.id));
  final secondScope = restoredWorkReadingScope(secondBook, record.branch, 1);
  final repackedMarks = ReadingMarksStore(
    store,
    secondBook,
    () => true,
    editionScope: secondScope,
  );
  expect((await repackedMarks.load()).single.toJson(), revisedMark.toJson());
}

void _verifyReadingRecordFormat(BookWorkArchive work, ReadingMark unanchored) {
  final record = work.reading.single;
  final originalRow = [
    record.branch,
    record.version,
    record.position,
    record.notes,
  ];
  BookWorkArchive decode(List<Object?> reading) => BookWorkArchive.fromJson({
    ...work.toJson(),
    'reading': [reading],
  });
  expect(decode(originalRow).reading.single.marks, isEmpty);
  expect(
    () => decode([record.branch, 9000, record.position, record.notes]),
    throwsFormatException,
  );
  for (final mark in [
    unanchored,
    record.marks.single.copyWith(section: 9000),
  ]) {
    expect(
      () => decode([
        ...originalRow,
        [mark.toJson()],
      ]),
      throwsFormatException,
    );
  }
}

Future<void> _verifyRecoveredAppend(
  LocalBookLibrary library,
  Book book,
  BookWorkArchive base,
  CancellationToken token,
) async {
  final parent = base.primary;
  final head = parent.history.length;
  Future<({BookWorkArchive work, ArchivedWorkBranch branch})> append(
    int version,
  ) => library.adoptArchivedChapter(
    book: book,
    source: parent,
    version: version,
    chapterId: parent.chapters.first.id,
    original: '第二种改写',
    modified: '直接续写旧分支',
    active: token.check,
    verifyDisplay: () async {},
  );
  await expectLater(append(head - 1), throwsFormatException);
  final updated = await append(head);
  expect(updated.branch.name, parent.name);
  expect(
    (updated.work.toJson()['history'] as List).take(head),
    base.toJson()['history'],
  );
  expect(updated.branch.history, hasLength(head + 1));
  expect(updated.work.branches, hasLength(2));
  await expectLater(append(head), throwsFormatException);
  final current = await library.archivedWork(book, token.check);
  expect(current.history, hasLength(head + 1));
  expect(
    current.additionalBranches.single.fork?.revision,
    parent.history.first.id,
  );
}

Future<void> _verifyArchiveRestoreSpace({
  bool withTranslation = false,
  bool withRevisions = false,
  bool withOrigins = false,
}) async {
  final source = await _WorkFixture.save();
  final original = withTranslation
      ? '合成原文😊。'
      : List.filled(20000, '合成场景记录').join('\n');
  await source.saveText(2, original);
  final translatedText = withTranslation ? '译' * 23990 : null;
  const corrected = '要随作品包一起恢复的人工校对。';
  final digest = versionTextDigest(original);
  final origin = translatedText == null
      ? null
      : await _seedArchiveTranslation(
          source,
          original,
          translatedText,
          correction: withRevisions ? corrected : null,
          withOrigin: withOrigins,
        );
  final archive = await _makeArchivedWork(source);
  await source.services.close();
  final fixture = MobileAppFixture();
  await fixture.initialize();
  addTearDown(fixture.dispose);
  final db = fixture.services.db;
  final store = fixture.services.books.store;
  final resident = Book(
    'local',
    BookKind.text,
    '原有藏书',
    '',
    Uri.parse('book:resident'),
  );
  final chapter = BookChapter('原有章节', resident.uri.replace(fragment: '1'));
  await store.saveBook(resident, chapters: [chapter], favorite: true);
  await store.saveTexts(resident, {chapter: '原有藏书继续可读'});
  final library = fixture.services.books.localBooks;
  final token = CancellationToken();
  final work = await library.previewArchive(archive, token);
  expect(work.work.translations, hasLength(withTranslation ? 1 : 0));
  expect(work.work.translations.firstOrNull?.hasOrigins ?? false, withOrigins);
  expect(
    work.work.translations.firstOrNull?.hasRevisions ?? false,
    withRevisions,
  );
  final initial =
      (await db.rows('PRAGMA page_count')).single['page_count'] as int;
  final limit = initial + 8;
  final applied = (await db.rows('PRAGMA max_page_count = $limit')).single;
  expect(applied['max_page_count'], limit);
  await expectLater(
    library.restoreArchive(work, token),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        startsWith('磁盘空间不足'),
      ),
    ),
  );
  expect(await store.entry(work.book), isNull);
  expect(await store.savedText(work.book), isEmpty);
  final archivedChapter = library.archiveChapter(
    work.book,
    work.work.chapters.last,
  );
  final adopted = BookAdoptedTranslationStore(store);
  expect(
    await adopted.load(work.book, archivedChapter, digest, token.check),
    isEmpty,
  );
  expect(await store.text(resident, chapter), '原有藏书继续可读');
  await db.rows('PRAGMA max_page_count = ${initial + 512}');
  final restored = await library.restoreArchive(work, token);
  expect(restored.id, work.book.id);
  final shelf = (await store.entry(restored))!;
  expect(await store.text(restored, shelf.chapters.last), original);
  if (translatedText != null) {
    final history = (await adopted.histories(
      restored,
      archivedChapter,
      digest,
      token.check,
    )).single;
    expect(history.current.value.origin, origin);
    expect(
      history.current.value.blocks.single.text,
      withRevisions ? corrected : translatedText,
    );
    if (withRevisions) {
      expect(history.revision(1)!.value.blocks.single.text, translatedText);
    }
  }
  expect(await store.text(resident, chapter), '原有藏书继续可读');
}

Future<AdoptedTranslationOrigin?> _seedArchiveTranslation(
  _WorkFixture source,
  String original,
  String translated, {
  String? correction,
  required bool withOrigin,
}) async {
  final store = source.services.books.store;
  final translations = BookAdoptedTranslationStore(store);
  final chapter = source.chapters.last;
  final digest = versionTextDigest(original);
  final origin = withOrigin
      ? (
          proof: (await store.provenTextFingerprint(source.book, chapter))!,
          settings: chapterTranslationSettings(
            'archive fixture model',
            versionTextDigest('archive fixture glossary'),
            null,
          ),
        )
      : null;
  await translations.save(
    source.book,
    chapter,
    AdoptedChapterTranslation('英语', digest, [
      (start: 0, end: original.length, text: translated),
    ], origin: origin),
    source.token.check,
  );
  if (correction == null) return origin;
  final history = await translations.histories(
    source.book,
    chapter,
    digest,
    source.token.check,
  );
  await translations.correct(
    source.book,
    chapter,
    history.single.current,
    {0: correction},
    source.token.check,
    (_) {},
  );
  return origin;
}

Future<void> _continueRecoveredBranch(
  WidgetTester tester,
  MobileAppFixture fixture,
  BookWorkReading work,
) async {
  await _openArchiveHistory(tester, fixture);
  await _chooseArchiveBranch(tester, fixture, '恢复时分出的副本');
  final read = find.widgetWithText(FilledButton, '阅读此分支').hitTestable();
  await fixture.waitFor(tester, () => read.evaluate().isNotEmpty);
  await tester.tap(read);
  const excerpt = '恢复后续写😊';
  await fixture.waitFor(tester, () => _reads(tester, excerpt));
  await tester.pumpAndSettle();
  final viewport = tester.widget<ReaderViewport>(
    find.byWidgetPredicate(
      (widget) => widget is ReaderViewport && widget.text.contains(excerpt),
    ),
  );
  final start = viewport.text.indexOf(excerpt);
  viewport.onReadSelection!((start: start, end: start + excerpt.length));
  final confirm = find.widgetWithText(FilledButton, '创建创意副本').hitTestable();
  await fixture.waitFor(tester, () => confirm.evaluate().isNotEmpty);
  await tester.tap(confirm);
  final adopt = find.widgetWithText(FilledButton, '采用到分支').hitTestable();
  await fixture.waitFor(tester, () => adopt.evaluate().isNotEmpty);
  await tester.enterText(find.byType(TextField).hitTestable(), '原分支继续😀');
  await tester.pump();
  await tester.tap(adopt);
  final continueBranch = find.text('继续此分支').hitTestable();
  await fixture.waitFor(tester, () => continueBranch.evaluate().isNotEmpty);
  await tester.tap(continueBranch);
  await fixture.waitFor(
    tester,
    () => find.text('已将改写采用到恢复分支').evaluate().isNotEmpty,
  );
  final library = work.books.localBooks;
  final state = (await tester.runAsync(
    () => library.archivedWork(work.book, () {}),
  ))!;
  expect(state.branches, hasLength(2));
  final branch = state.additionalBranches.single;
  expect(branch.history, hasLength(3));
  expect(
    await tester.runAsync(
      () => library.archivedText(
        work.book,
        state,
        branch.history.last.modified,
        () {},
      ),
    ),
    '原分支继续😀',
  );
}

Future<void> _verifyRecoveredTextExport(
  MobileAppFixture fixture,
  BookWorkReading work,
  CancellationToken token,
) async {
  final output = await _exportWorkArchive(
    fixture.directory,
    'selected.txt',
    (output) async => expect(
      await work.exportPinned(
        BookTextExportFormat.plainText,
        token,
        visible: () => true,
        output: output,
      ),
      3,
    ),
  );
  expect(
    await output.readAsString(),
    '故事\n作者\n\n第一章\n\n在码头继续😊\n\n第二章\n\n第二章原文😊\n\n第三章\n\n第三章原文😊\n\n',
  );
  const channel = MethodChannel('test/recovered_export_revocation');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];
  messenger.setMockMethodCallHandler(channel, (call) async {
    calls.add(call.method);
    if (call.method == 'chooseProtectedBookExport') {
      work.books.setActiveKinds({});
      return true;
    }
    if (call.method == 'cancelProtectedBookExport') return null;
    expect(call.method, 'finishProtectedBookExport');
    expect((call.arguments as Map)['commit'], isFalse);
    return false;
  });
  try {
    await expectLater(
      work.exportPinned(
        BookTextExportFormat.markdown,
        token,
        visible: () => true,
        output: ProtectedBookExport(
          android: true,
          channel: channel,
          temporaryDirectory: () async => fixture.directory,
        ),
      ),
      throwsA(isA<RequestCancelled>()),
    );
    expect(calls, [
      'chooseProtectedBookExport',
      'cancelProtectedBookExport',
      'finishProtectedBookExport',
    ]);
    expect(await output.exists(), isTrue);
    expect(
      await fixture.directory.list().any(
        (item) => item.path.contains('zero-book-export-'),
      ),
      isFalse,
    );
  } finally {
    messenger.setMockMethodCallHandler(channel, null);
    work.books.setActiveKinds(BookKind.values.toSet());
  }
}

Future<void> _exportHistoricalEdition(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    paths,
    (_) async => fixture.directory.path,
  );
  try {
    final notes = find.byTooltip('标注与笔记').hitTestable();
    await fixture.waitFor(tester, () => notes.evaluate().isNotEmpty);
    await tester.tap(notes);
    await tester.pumpAndSettle();
    await tester.tap(find.text('另存选定版本').hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Markdown (.md)').hitTestable());
    await fixture.waitFor(
      tester,
      () => find.text('已保存 3 章').evaluate().isNotEmpty,
    );
    final file = File('${fixture.directory.path}/selected.md');
    expect(
      await tester.runAsync(file.readAsString),
      '# 故事\n\n作者\n\n## 第一章\n\n第一种改写\n\n## 第二章\n\n第二章原文😊\n\n## 第三章\n\n第三章原文😊\n\n',
    );
  } finally {
    messenger.setMockMethodCallHandler(paths, null);
  }
}

Future<File> _exportWorkArchive(
  Directory root,
  String filename,
  Future<void> Function(ProtectedBookExport) save,
) async {
  final file = File('${root.path}/$filename');
  await withBookArchiveOutput(file, save);
  return file;
}

Future<File> _makeArchivedWork(
  _WorkFixture fixture, {
  bool multiple = false,
  bool withScopedNotes = false,
}) async {
  final variants = fixture.variants(0);
  final chapter = await fixture.adopt(0, '第一种改写');
  await fixture.recordFate(
    0,
    chapter,
    '阿岚',
    '仍然活着',
    entity: withScopedNotes ? '北门的阿岚' : '',
  );
  final note = (await variants.storyEntries(
    branchId: chapter.id,
    revision: chapter.revisions.single,
    token: fixture.token,
  )).single;
  await variants.lockStoryEntry(
    branchId: chapter.id,
    revision: chapter.revisions.single,
    token: fixture.token,
    id: note.id,
    locked: true,
    expected: note.digest,
  );
  if (withScopedNotes) {
    await variants.saveStoryEntry(
      branchId: chapter.id,
      revision: chapter.revisions.single,
      token: fixture.token,
      entry: const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '尾章暗号',
        property: '揭晓内容',
        content: '最后才公开的旗帜位置。',
        activeChapters: (first: 3, last: null),
      ),
    );
  }
  final first = await variants.addChapterToWorkBranch(
    chapterBranchId: chapter.id,
    chapterRevision: chapter.revisions.single,
    token: fixture.token,
    newName: '离线故事线',
  );
  final next = await fixture.adopt(0, '第二种改写', replacing: chapter);
  final second = await variants.addChapterToWorkBranch(
    chapterBranchId: chapter.id,
    chapterRevision: next.revisions.last,
    token: fixture.token,
    existing: first,
  );
  if (multiple) {
    await variants.forkWorkBranch(
      source: second,
      revision: first.head!,
      name: '历史分出的分支',
      token: fixture.token,
    );
    await fixture.saveText(1, '第二章新的底本😊');
    final alternate = await fixture.adopt(1, '另一分支的第二章');
    final other = fixture.variants(1);
    await fixture.recordFate(1, alternate, '青羽', '远走他乡');
    await other.addChapterToWorkBranch(
      chapterBranchId: alternate.id,
      chapterRevision: alternate.revisions.single,
      token: fixture.token,
      newName: '另一分支',
    );
    await other.createWorkBranch('空白分支', fixture.token);
  }
  return fixture.archive(second, multiple: multiple);
}

final class _WorkFixture {
  _WorkFixture(this.root, this.services, this.book, this.chapters);
  final Directory root;
  final AppServices services;
  final Book book;
  final List<BookChapter> chapters;
  final token = CancellationToken();

  static Future<_WorkFixture> save({Set<int> omit = const {}}) async {
    final root = await Directory.systemTemp.createTemp('work-branch-');
    final services = AppServices.scoped(root, AppDatabase.memory());
    addTearDown(() async {
      await services.close();
      await root.delete(recursive: true);
    });
    await services.settings.load();
    await services.supervision.load();
    final books = services.books;
    final source = bookFixtureSource('work-branch.example');
    await books.importSources([source]);
    await books.saveSource(source, {'enabled': true});
    final book = Book(
      source.id,
      BookKind.text,
      '故事',
      '作者',
      source.endpoint.resolve('/work'),
    );
    final chapters = [
      for (final (index, label) in ['第一章', '第二章', '第三章'].indexed)
        BookChapter(label, source.endpoint.resolve('/chapter/$index')),
    ];
    await books.store.saveBook(book, chapters: chapters, favorite: true);
    final fixture = _WorkFixture(root, services, book, chapters);
    for (final (index, chapter) in chapters.indexed) {
      if (!omit.contains(index)) {
        await fixture.saveText(index, '${chapter.title}原文😊');
      }
    }
    return fixture;
  }

  Future<void> saveText(int index, String text) async {
    final books = services.books;
    final chapter = chapters[index];
    final proof = await books.downloadGuard.capture(
      book,
      chapter,
      book,
      chapter,
    );
    final lease = books.downloadGuard.lease();
    await books.store.saveProvenText(
      book,
      chapter,
      text,
      proof,
      () => books.downloadGuard.validate(proof, expected: lease),
    );
  }

  BookChapterVariants variants(int index) =>
      BookChapterVariants(services.books, book, chapters[index]);

  Future<void> recordFate(
    int index,
    BookChapterBranch branch,
    String subject,
    String content, {
    String entity = '',
    String perspective = '',
    List<String> aliases = const [],
  }) => variants(index).saveStoryEntry(
    branchId: branch.id,
    revision: branch.revisions.single,
    token: token,
    entry: BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: subject,
      entity: entity,
      property: '存亡',
      perspective: perspective,
      aliases: aliases,
      content: content,
      checked: true,
    ),
  );

  Future<BookChapterBranch> adopt(
    int index,
    String text, {
    BookChapterBranch? replacing,
  }) async {
    final snapshot = await BookReadingSnapshotReader(
      services.books,
    ).readLocal(book, chapters[index], token);
    return variants(index).adopt(
      anchor: snapshot.anchor(0, snapshot.body.length),
      start: 0,
      end: snapshot.body.length,
      name: replacing?.name ?? '${chapters[index].title}的分支',
      text: text,
      token: token,
      branchId: replacing?.id,
      expectedHead: replacing?.revisions.last,
    );
  }

  Future<int> textBlocks() async =>
      (await services.books.store.db.rows(
            'SELECT count(*) AS total FROM app_meta WHERE key GLOB ?',
            ['books_variants:${book.id}:text:*'],
          )).single['total']
          as int;

  Future<int> workHistoryRows() async =>
      (await services.db.rows(
            'SELECT count(*) AS total FROM app_meta WHERE key GLOB ?',
            ['books_variants:${book.id}:work:history:*'],
          )).single['total']
          as int;

  Future<File> archive(BookWorkBranch edition, {bool multiple = false}) =>
      _exportWorkArchive(
        root,
        'work.zpwork',
        (output) => variants(0).backupWorkBranch(
          edition,
          token,
          visible: () => true,
          includeAllBranches: multiple,
          output: output,
        ),
      );

  Future<String> export(BookWorkBranch edition) async {
    final selected = await variants(
      0,
    ).workEdition(edition.id, edition.head!, token);
    final edits = <BookOfflineChapterEdit>[];
    for (final item in selected.changed) {
      final change = await BookChapterVariants(
        services.books,
        book,
        item.chapter,
      ).read(branchId: item.branch, revision: item.revision, token: token);
      edits.add((
        chapterId: item.chapter.id,
        sourceDigest: change.sourceDigest,
        proofFingerprint: change.proofFingerprint,
        original: change.original,
        modified: change.modified,
      ));
    }
    const channel = MethodChannel('test/work_branch_export');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var contents = '';
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'chooseProtectedBookExport':
          return true;
        case 'writeProtectedBookExport':
          contents = await File(
            (call.arguments as Map)['path'] as String,
          ).readAsString();
          return null;
        case 'finishProtectedBookExport':
          expect((call.arguments as Map)['commit'], isTrue);
          return true;
      }
      fail('Unexpected ${call.method}');
    });
    try {
      expect(
        await BookOfflineExport(
          services.books,
          output: ProtectedBookExport(
            android: true,
            channel: channel,
            temporaryDirectory: () async => root,
          ),
        ).save(
          book,
          selected.catalog,
          token,
          visible: () => true,
          version: (label: edition.name, chapters: edits),
          pinnedBase: selected.proofs,
        ),
        chapters.length,
      );
    } finally {
      messenger.setMockMethodCallHandler(channel, null);
    }
    return contents;
  }
}

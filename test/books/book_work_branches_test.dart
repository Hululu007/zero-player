import 'dart:io';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/data/book_adopted_translation_store.dart';
import 'package:zero_player/features/books/data/book_creative_drafts.dart';
import 'package:zero_player/features/books/data/book_offline_export.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/data/book_work_archive_file.dart';
import 'package:zero_player/features/books/data/local_book_library.dart';
import 'package:zero_player/features/books/data/reading_marks_store.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_adopted_translation.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/books/domain/book_work_archive.dart';
import 'package:zero_player/features/books/domain/reading_mark.dart';
import 'package:zero_player/features/books/presentation/book_detail_page.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/books_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/book_archive_output_fixture.dart';
import '../../test_support/book_fixture_source.dart';
import '../../test_support/mobile_app_fixture.dart';

part 'book_work_branch_fixture.dart';
part 'book_work_draft_adoption_fixture.dart';
part 'book_work_draft_facts_fixture.dart';
part 'book_work_merge_cases.dart';
part 'book_work_story_index_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'work histories pin chapter revisions and export independently',
    _verifyHistory,
  );
  test(
    'an adopted chapter keeps its verified base after a new download',
    _verifyDownloadedBaseHistory,
  );
  test(
    'branch search only reads pinned proofs and stops an interrupted batch',
    _verifyHistoricalSearchBatch,
  );
  test(
    'historical forks share existing rows and adopt later revisions independently',
    _verifyFork,
  );
  _registerWorkDraftAdoptionTests();
  _registerWorkMergeTests();
  test(
    'draft facts retire prior evidence, invalidate dependencies and recover offline',
    _verifyWorkDraftFactChanges,
  );
  test(
    'branch management retains descendant history and archive state across removal',
    _verifyBranchManagement,
  );
  test(
    'a rollback preserves old versions and the recovered edition uses the chosen history',
    _verifyWorkRollback,
  );
  test(
    'work notes retain their history and respect the chosen scope',
    _verifyStoryScope,
  );
  test(
    'editing and locking whole-work notes creates a separate version for that branch',
    _verifyFrozenWorkStoryEditing,
  );
  test(
    'dependency review propagates through the selected facts without disclosing later notes',
    _verifyStoryDependencyReview,
  );
  test(
    'fact conflicts require overlapping chapters and hide future facts',
    _verifyStoryChapterWindows,
  );
  test(
    'the scoped story index preserves identity, causal review, and archive history',
    _verifyScopedStoryIdentity,
  );
  test(
    'a conflicting legacy name stays unresolved beside identified facts',
    _verifyAmbiguousStoryIdentity,
  );
  test(
    'adding missing originals creates a new edition with stable catalog order',
    _verifyMissingCatalog,
  );
  test(
    'a work archive restores original text and pinned notes in a new offline library',
    _verifyArchivedWork,
  );
  test(
    'a recovered edition forks offline and keeps the original package and old history',
    _verifyRecoveredFork,
  );
  test(
    'SQLite space exhaustion rolls back archived chapters and allows a retry',
    _verifyArchiveRestoreSpace,
  );
  test(
    'SQLite space exhaustion during adopted translation restore rolls back the work',
    () => _verifyArchiveRestoreSpace(withTranslation: true),
  );
  test(
    'SQLite space exhaustion during translation history restore rolls back before retry',
    () =>
        _verifyArchiveRestoreSpace(withTranslation: true, withRevisions: true),
  );
  test(
    'SQLite space exhaustion rolls back translation settings and proofreading before retry',
    () => _verifyArchiveRestoreSpace(
      withTranslation: true,
      withRevisions: true,
      withOrigins: true,
    ),
  );
  test(
    'archive reading records follow their historical edition across libraries',
    _verifyArchivedReadingRecords,
  );
  for (final multiple in [false, true]) {
    testWidgets(
      'the reader reopens a ${multiple ? 'multi' : 'single'}-branch archive offline',
      (tester) => _checkArchiveReader(tester, multiple),
      variant: const TargetPlatformVariant({TargetPlatform.windows}),
    );
  }
}

Future<void> _verifyFork() async {
  final fixture = await _WorkFixture.save();
  final variants = fixture.variants(0);
  final originalEdit = await fixture.adopt(0, '较早的正文');
  final first = await variants.addChapterToWorkBranch(
    chapterBranchId: originalEdit.id,
    chapterRevision: originalEdit.revisions.single,
    token: fixture.token,
    newName: '最初分支',
  );
  final follow = await fixture.adopt(0, '父分支的新正文', replacing: originalEdit);
  final parent = await variants.addChapterToWorkBranch(
    chapterBranchId: follow.id,
    chapterRevision: follow.revisions.last,
    token: fixture.token,
    existing: first,
  );
  final historicalHead = first.head!;
  final bodyCount = await fixture.textBlocks();
  final revisionRows = await fixture.workHistoryRows();
  final fork = await variants.forkWorkBranch(
    source: parent,
    revision: historicalHead,
    name: '从历史分出',
    token: fixture.token,
  );
  expect(fork.fork, (branch: parent.id, revision: historicalHead, number: 1));
  expect(fork.head, historicalHead);
  expect(await fixture.textBlocks(), bodyCount);
  expect(await fixture.workHistoryRows(), revisionRows);
  await expectLater(
    variants.workEdition(fork.id, parent.head!, fixture.token),
    throwsFormatException,
  );

  final other = await fixture.adopt(1, '子分支继续改写');
  final child = await fixture
      .variants(1)
      .addChapterToWorkBranch(
        chapterBranchId: other.id,
        chapterRevision: other.revisions.single,
        token: fixture.token,
        existing: fork,
      );
  expect(child.fork, fork.fork);
  expect(
    (await variants.workHistory(
      child.id,
      fixture.token,
    )).map((entry) => entry.id),
    [child.head, historicalHead],
  );
  expect(
    await fixture.export(child),
    allOf(contains('较早的正文'), contains('子分支继续改写'), isNot(contains('父分支的新正文'))),
  );
  expect(
    await fixture.export(parent),
    allOf(contains('父分支的新正文'), isNot(contains('子分支继续改写'))),
  );

  final nested = await variants.forkWorkBranch(
    source: child,
    revision: historicalHead,
    name: '再次分出',
    token: fixture.token,
  );
  expect(
    (await variants.workHistory(nested.id, fixture.token)).single.id,
    historicalHead,
  );
  final file = await fixture.archive(child, multiple: true);
  await BookWorkArchiveReader.open(file, fixture.token, (reader) async {
    expect(reader.work.fork, (branch: parent.name, revision: historicalHead));
    expect(reader.work.historyCount, 3);
    expect(reader.work.additionalBranches.last.fork, (
      branch: child.name,
      revision: historicalHead,
    ));
  });
}

Future<void> _verifyBranchManagement() async {
  final fixture = await _WorkFixture.save();
  final variants = fixture.variants(0);
  final token = fixture.token;
  final edit = await fixture.adopt(0, '应被子分支保留');
  final parent = await variants.addChapterToWorkBranch(
    chapterBranchId: edit.id,
    chapterRevision: edit.revisions.single,
    token: token,
    newName: '原分支名称',
  );
  final child = await variants.forkWorkBranch(
    source: parent,
    revision: parent.head!,
    name: '仍在阅读的子分支',
    token: token,
  );
  final edition = (await variants.workHistory(parent.id, token)).single;
  final oldReader = BookWorkReading.fromWork(
    variants: variants,
    branch: parent,
    revision: edition,
    edition: await variants.workEdition(parent.id, edition.id, token),
  );
  final blocks = await fixture.textBlocks();
  final rows = await fixture.workHistoryRows();
  final renamed = await variants.updateWorkBranch(
    expected: parent,
    token: token,
    name: '已更名的原分支',
  );
  expect(renamed.id, parent.id);
  expect(renamed.head, parent.head);
  await expectLater(
    variants.updateWorkBranch(expected: parent, token: token, name: '过期改名'),
    throwsFormatException,
  );
  final archived = await variants.updateWorkBranch(
    expected: renamed,
    token: token,
    state: BookWorkBranchState.archived,
  );
  expect(await variants.workBranches(token), [child]);
  expect(await variants.workBranches(token, includeArchived: true), [
    archived,
    child,
  ]);
  await expectLater(
    variants.createWorkBranch(archived.name, token),
    throwsFormatException,
  );
  final archivedFile = await fixture.archive(child, multiple: true);
  await BookWorkArchiveReader.open(archivedFile, token, (reader) async {
    expect(reader.work.additionalBranches.single.archived, isTrue);
    expect(reader.work.fork?.branch, renamed.name);
    expect(reader.work.historyCount, 1);
  });
  await variants.updateWorkBranch(
    expected: archived,
    token: token,
    state: BookWorkBranchState.removed,
  );
  expect(await variants.workBranches(token, includeArchived: true), [child]);
  await expectLater(
    oldReader.read(fixture.chapters.first, token),
    throwsFormatException,
  );
  expect(await fixture.export(child), contains('应被子分支保留'));
  expect(await fixture.textBlocks(), blocks);
  expect(await fixture.workHistoryRows(), rows);
  final remaining = await fixture.archive(child, multiple: true);
  await BookWorkArchiveReader.open(remaining, token, (reader) async {
    expect(reader.work.branches.single.name, child.name);
    expect(reader.work.historyCount, 1);
    expect(await reader.text(reader.work.history.single.modified), '应被子分支保留');
  });
  final reused = await variants.createWorkBranch(archived.name, token);
  expect(reused.id, isNot(parent.id));
}

Future<void> _verifyWorkRollback() async {
  final fixture = await _WorkFixture.save();
  final token = fixture.token;
  final variants = fixture.variants(0);
  final firstEdit = await fixture.adopt(0, '早期改写仍在');
  final first = await variants.addChapterToWorkBranch(
    chapterBranchId: firstEdit.id,
    chapterRevision: firstEdit.revisions.single,
    token: token,
    newName: '可回退的故事线',
  );
  final laterEdit = await fixture.adopt(1, '后续被回退的改写');
  final second = await fixture
      .variants(1)
      .addChapterToWorkBranch(
        chapterBranchId: laterEdit.id,
        chapterRevision: laterEdit.revisions.single,
        token: token,
        existing: first,
      );
  final child = await variants.forkWorkBranch(
    source: second,
    revision: second.head!,
    name: '子分支保持第二版',
    token: token,
  );
  final blocks = await fixture.textBlocks();
  final rolled = await variants.rollbackWorkBranch(
    expected: second,
    revision: first.head!,
    token: token,
  );
  expect(rolled.count, 3);
  expect(await fixture.textBlocks(), blocks);
  expect(await fixture.workHistoryRows(), 3);
  final history = await variants.workHistory(rolled.id, token);
  expect(history.map((item) => item.id), [
    rolled.head,
    second.head,
    first.head,
  ]);
  expect(history.first.restoredFrom, first.head);
  expect(
    await fixture.export(rolled),
    allOf(contains('早期改写仍在'), contains('第二章原文😊'), isNot(contains('后续被回退的改写'))),
  );
  expect(await fixture.export(child), contains('后续被回退的改写'));
  await expectLater(
    variants.rollbackWorkBranch(
      expected: second,
      revision: first.head!,
      token: token,
    ),
    throwsFormatException,
  );
  final continued = await fixture.adopt(2, '从回退版本续写');
  final latest = await fixture
      .variants(2)
      .addChapterToWorkBranch(
        chapterBranchId: continued.id,
        chapterRevision: continued.revisions.single,
        token: token,
        existing: rolled,
      );
  final file = await fixture.archive(latest, multiple: true);
  await fixture.services.close();
  await _verifyRecoveredRollback(file, token, first.head!);
}

Future<void> _verifyRecoveredRollback(
  File file,
  CancellationToken token,
  String restoredFrom,
) async {
  final destination = MobileAppFixture();
  await destination.initialize();
  addTearDown(destination.dispose);
  final books = destination.services.books;
  final library = books.localBooks;
  final preview = await library.previewArchive(file, token);
  final book = await library.restoreArchive(preview, token);
  final work = await library.archivedWork(book, token.check);
  expect(work.history[2].restoredFrom, restoredFrom);
  final invalid = work.toJson();
  final changedHistory = invalid['history'] as List;
  final rollback = changedHistory[2] as List;
  rollback[rollback.length - 1] = work.history.last.id;
  expect(() => BookWorkArchive.fromJson(invalid), throwsFormatException);
  final previous = BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: work,
    branch: work.primary,
    version: 2,
  );
  final current = BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: work,
    branch: work.primary,
    version: 4,
  );
  expect((await previous.read(previous.chapters[1], token)).body, '后续被回退的改写');
  expect((await current.read(current.chapters[0], token)).body, '早期改写仍在');
  expect((await current.read(current.chapters[1], token)).body, '第二章原文😊');
  expect((await current.read(current.chapters[2], token)).body, '从回退版本续写');
}

Future<void> _verifyFrozenWorkStoryEditing() async {
  final fixture = await _WorkFixture.save();
  final token = fixture.token;
  final chapter = fixture.chapters.first;
  final variants = fixture.variants(0);
  final edit = await fixture.adopt(0, '采用的正文');
  await fixture.recordFate(0, edit, '阿岚', '留在船上');
  final first = await variants.addChapterToWorkBranch(
    chapterBranchId: edit.id,
    chapterRevision: edit.revisions.single,
    token: token,
    newName: '独立设定的分支',
  );
  final sibling = await variants.forkWorkBranch(
    source: first,
    revision: first.head!,
    name: '保留原设定的分支',
    token: token,
  );
  Future<BookStoryEntry> note(BookWorkBranch branch) async =>
      (await variants.workStory(
        branch.id,
        branch.head!,
        token,
        firstChapterId: chapter.id,
        lastChapterId: chapter.id,
      )).notes.single.entry;

  final existing = await note(first);
  final changed = BookStoryEntry(
    id: existing.id,
    kind: existing.kind,
    subject: existing.subject,
    property: existing.property,
    content: '到码头等候',
  );
  final bodies = await fixture.textBlocks();
  final updated = await variants.saveWorkStoryEntry(
    expected: first,
    chapterId: chapter.id,
    entry: changed,
    entryDigest: existing.digest,
    token: token,
  );
  expect((await note(first)).content, '留在船上');
  expect((await note(sibling)).content, '留在船上');
  expect((await note(updated)).content, '到码头等候');
  expect(
    (await variants.storyEntries(
      branchId: edit.id,
      revision: edit.revisions.single,
      token: token,
    )).single.content,
    '留在船上',
  );
  final entry = await note(updated);
  final locked = await variants.lockWorkStoryEntry(
    expected: updated,
    chapterId: chapter.id,
    id: entry.id,
    entryDigest: entry.digest,
    locked: true,
    token: token,
  );
  final after = await note(locked);
  expect(after.locked, isTrue);
  expect((await note(updated)).locked, isFalse);
  await expectLater(
    variants.saveWorkStoryEntry(
      expected: locked,
      chapterId: chapter.id,
      entry: changed,
      entryDigest: after.digest,
      token: token,
    ),
    throwsFormatException,
  );
  expect(await fixture.textBlocks(), bodies);
  final file = await fixture.archive(locked, multiple: true);
  await BookWorkArchiveReader.open(file, token, (reader) async {
    expect(reader.work.history.map((version) => version.notes.single.content), [
      '留在船上',
      '到码头等候',
      '到码头等候',
    ]);
    expect(reader.work.history.last.notes.single.locked, isTrue);
    expect(
      reader.work.additionalBranches.single.history.single.notes.single.content,
      '留在船上',
    );
  });
}

Future<void> _verifyStoryDependencyReview() async {
  final fixture = await _WorkFixture.save();
  final token = fixture.token;
  final variants = fixture.variants(0);
  BookWorkBranch? work;
  for (final index in [0, 1, 2]) {
    final draft = await fixture.adopt(index, '场景 ${index + 1}');
    work = await fixture
        .variants(index)
        .addChapterToWorkBranch(
          chapterBranchId: draft.id,
          chapterRevision: draft.revisions.single,
          token: token,
          existing: work,
          newName: index == 0 ? '因果索引分支' : null,
        );
  }

  Future<BookWorkStoryIndex> index(BookWorkBranch branch, int from, int to) =>
      variants.workStory(
        branch.id,
        branch.head!,
        token,
        firstChapterId: fixture.chapters[from].id,
        lastChapterId: fixture.chapters[to].id,
      );

  Future<BookWorkBranch> record(
    BookWorkBranch branch,
    int chapter,
    String subject,
    String value, {
    BookStoryEntry? prior,
    BookStoryEntry? dependency,
  }) => variants.saveWorkStoryEntry(
    expected: branch,
    chapterId: fixture.chapters[chapter].id,
    entry: BookStoryEntry(
      id: prior?.id ?? '',
      kind: BookStoryEntryKind.fact,
      subject: subject,
      property: '因果条件',
      content: value,
      checked: true,
      dependencies: {if (dependency != null) dependency.id: dependency.digest},
    ),
    entryDigest: prior?.digest,
    token: token,
  );

  final origin = await record(work!, 0, '阿岚', '生还');
  final fate = (await index(origin, 0, 0)).notes.single.entry;
  final succession = await record(origin, 1, '印信', '交给继承人', dependency: fate);
  final seal = (await index(succession, 1, 1)).notes.single.entry;
  final ordered = await record(
    succession,
    2,
    '守卫',
    '以印信校验身份',
    dependency: seal,
  );
  expect(
    (await index(ordered, 0, 2)).notes.every((item) => item.review.checked),
    isTrue,
  );
  final revised = await record(ordered, 0, '阿岚', '身份暂未确认', prior: fate);
  final report = await index(revised, 0, 2);
  expect(
    report.notes
        .where((item) => item.review.dependencyNeedsReview)
        .map((item) => item.entry.subject),
    ['印信', '守卫'],
  );
  expect(
    (await index(ordered, 0, 2)).notes.every((item) => item.review.checked),
    isTrue,
  );
  final firstOnly = await index(revised, 0, 0);
  expect(firstOnly.notes.map((item) => item.entry.subject), ['阿岚']);
  final lastOnly = await index(revised, 2, 2);
  expect(lastOnly.notes.single.entry.subject, '守卫');
  expect(lastOnly.notes.single.review.dependencyNeedsReview, isTrue);
  expect(lastOnly.notes.single.review.checked, isFalse);
}

Future<void> _verifyRecoveredFork() async {
  final source = await _WorkFixture.save();
  final file = await _makeArchivedWork(source, multiple: false);
  await source.services.close();
  final destination = MobileAppFixture();
  await destination.initialize();
  addTearDown(destination.dispose);
  final books = destination.services.books;
  final library = books.localBooks;
  final token = CancellationToken();
  final preview = await library.previewArchive(file, token);
  final book = await library.restoreArchive(preview, token);
  final baseKey = 'books_variants:${book.id}:archive';
  final registered = await books.store.readBookValue(book, baseKey);
  final original = await library.archivedWork(book, token.check);
  final view = BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: original,
    branch: original.primary,
    version: 1,
  );
  final chapter = view.chapters.first;
  final shown = (await view.read(chapter, token)).body;
  expect(shown, '第一种改写');
  Future<({BookWorkArchive work, ArchivedWorkBranch branch})> fork(
    Future<void> Function() verify,
  ) => library.adoptArchivedChapter(
    book: book,
    source: original.primary,
    version: 1,
    chapterId: chapter.uri.fragment,
    forkName: '断开来源后的续写',
    original: shown,
    modified: '在码头继续😊',
    active: token.check,
    verifyDisplay: verify,
  );
  Future<int> storedBlocks() async =>
      (await books.store.db.rows(
            'SELECT count(*) AS amount FROM app_meta WHERE key GLOB ?',
            ['$baseKey:text:*'],
          )).single['amount']
          as int;
  final count = await storedBlocks();
  await expectLater(
    fork(() async => throw const RequestCancelled()),
    throwsA(isA<RequestCancelled>()),
  );
  expect(await storedBlocks(), count);
  expect((await library.archivedWork(book, token.check)).branches.length, 1);
  final edited = await fork(
    () async => expect((await view.read(chapter, token)).body, shown),
  );
  expect(await storedBlocks(), count + 1);
  expect(await books.store.readBookValue(book, baseKey), registered);
  expect(edited.branch.fork?.revision, original.history.first.id);
  expect(edited.branch.history.last.notes.single.subject, '阿岚');
  final latest = BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: edited.work,
    branch: edited.branch,
    version: 2,
  );
  expect((await latest.read(chapter, token)).body, '在码头继续😊');
  expect((await view.read(chapter, token)).body, shown);
  expect((await library.restoreArchive(preview, token)).id, book.id);
  expect(
    (await library.archivedWork(book, token.check)).branches.last.name,
    edited.branch.name,
  );
  await _verifyRecoveredTextExport(destination, latest, token);
  await _verifyRecoveredAppend(library, book, original, token);
  expect(await books.store.readBookValue(book, baseKey), registered);
  await _verifyRepackedArchive(destination, book, edited.branch.name, token);
}

Future<void> _verifyRepackedArchive(
  MobileAppFixture source,
  Book book,
  String branchName,
  CancellationToken token,
) async {
  final file = await _exportWorkArchive(
    source.directory,
    'updated.zpwork',
    (output) => source.services.books.localBooks.backupRecoveredArchive(
      book,
      token,
      visible: () => true,
      output: output,
    ),
  );
  await source.services.close();
  final target = MobileAppFixture();
  await target.initialize();
  addTearDown(target.dispose);
  final books = target.services.books;
  final preview = await books.localBooks.previewArchive(file, token);
  final restored = await books.localBooks.restoreArchive(preview, token);
  final work = await books.localBooks.archivedWork(restored, token.check);
  final branch = work.branches.singleWhere((item) => item.name == branchName);
  final edition = BookWorkReading.fromArchive(
    books: books,
    book: restored,
    work: work,
    branch: branch,
    version: branch.history.length,
  );
  expect((await edition.read(edition.chapters.first, token)).body, '在码头继续😊');
}

Future<void> _verifyHistory() async {
  final fixture = await _WorkFixture.save();
  final first = fixture.variants(0);
  final second = fixture.variants(1);
  final chapterOne = await fixture.adopt(0, '第一种改写😀');
  final chapterTwo = await fixture.adopt(1, '第二章改写😀');
  final originalBlockCount = await fixture.textBlocks();
  final began = await first.addChapterToWorkBranch(
    chapterBranchId: chapterOne.id,
    chapterRevision: chapterOne.revisions.single,
    token: fixture.token,
    newName: '改写全书',
  );
  final current = await second.addChapterToWorkBranch(
    chapterBranchId: chapterTwo.id,
    chapterRevision: chapterTwo.revisions.single,
    token: fixture.token,
    existing: began,
  );
  expect(await fixture.textBlocks(), originalBlockCount);
  expect(await first.workBranches(fixture.token), [current]);
  expect(
    (await second.workHistory(
      current.id,
      fixture.token,
    )).map((item) => item.id),
    [current.head, began.head],
  );
  expect(
    (await second.workHistory(
      current.id,
      fixture.token,
      before: current.head,
    )).single.id,
    began.head,
  );
  await expectLater(
    second.addChapterToWorkBranch(
      chapterBranchId: chapterTwo.id,
      chapterRevision: chapterTwo.revisions.single,
      token: fixture.token,
      existing: began,
    ),
    throwsFormatException,
  );
  expect(
    await second.addChapterToWorkBranch(
      chapterBranchId: chapterTwo.id,
      chapterRevision: chapterTwo.revisions.single,
      token: fixture.token,
      existing: current,
    ),
    current,
  );
  await fixture.adopt(0, '本章不同的修订', replacing: chapterOne);
  expect(await fixture.export(began), contains('第一种改写😀\n\n第二章\n\n第二章原文😊'));
  expect(
    await fixture.export(current),
    contains('第一种改写😀\n\n第二章\n\n第二章改写😀\n\n第三章\n\n第三章原文😊'),
  );
  expect(
    (await fixture.services.books.store.provenText(
      fixture.book,
      fixture.chapters.first,
    ))!.body,
    '第一章原文😊',
  );

  final store = fixture.services.books.store;
  final key = 'books_variants:${fixture.book.id}:work:history:${began.head}';
  final damaged = (await store.read(key)) as List;
  damaged[2] = fixture.chapters[1].id;
  await store.write(key, damaged);
  await expectLater(
    first.openWorkVersion(current.id, current.head, fixture.token),
    throwsFormatException,
  );
}

Future<void> _verifyDownloadedBaseHistory() async {
  final fixture = await _WorkFixture.save();
  final variants = fixture.variants(0);
  final branch = await fixture.adopt(0, '第一章改写😀');
  final revision = branch.revisions.single;
  final work = await variants.addChapterToWorkBranch(
    chapterBranchId: branch.id,
    chapterRevision: revision,
    token: fixture.token,
    newName: '保留旧底本',
  );
  final before = await variants.read(
    branchId: branch.id,
    revision: revision,
    token: fixture.token,
  );

  final books = fixture.services.books;
  final chapter = fixture.chapters.first;
  await fixture.saveText(0, '重新下载的第一章😊');
  await fixture.saveText(1, '重新下载的第二章😊');
  await books.store.saveBook(
    fixture.book,
    chapters: fixture.chapters.reversed.toList(),
  );

  final live = await BookReadingSnapshotReader(
    books,
  ).read(fixture.book, chapter, fixture.token);
  expect(live.body, '重新下载的第一章😊');
  expect(live.proofFingerprint, isNot(before.proofFingerprint));
  expect(await variants.branches(fixture.token), isEmpty);
  final historical = await variants.branches(
    fixture.token,
    includeEarlier: true,
  );
  expect(historical.single.id, branch.id);
  expect(historical.single.historical, isTrue);
  expect(
    await variants.read(
      branchId: branch.id,
      revision: revision,
      token: fixture.token,
    ),
    before,
  );
  expect(before.original, '第一章原文😊');
  expect(
    await fixture.export(work),
    contains('第一章改写😀\n\n第二章\n\n第二章原文😊\n\n第三章'),
  );

  await books.blockSource(bookFixtureSource('work-branch.example'));
  await expectLater(
    variants.read(
      branchId: branch.id,
      revision: revision,
      token: fixture.token,
    ),
    throwsA(isA<ContentBlocked>()),
  );
  await expectLater(fixture.export(work), throwsA(isA<ContentBlocked>()));
}

Future<void> _verifyStoryScope() async {
  final fixture = await _WorkFixture.save();
  final first = fixture.variants(0);
  final chapterOne = await fixture.adopt(0, '阿岚获救');
  final chapterTwo = await fixture.adopt(1, '葬礼上的传言');
  final revision = chapterOne.revisions.single;
  await fixture.recordFate(0, chapterOne, '阿岚', '仍然活着', aliases: ['小岚']);
  await fixture.recordFate(0, chapterOne, '阿岚', '已死亡', perspective: '同行者');
  final before = await first.addChapterToWorkBranch(
    chapterBranchId: chapterOne.id,
    chapterRevision: revision,
    token: fixture.token,
    newName: '阿岚的故事线',
  );
  await fixture.recordFate(1, chapterTwo, '小岚', '已死亡');
  final current = await fixture
      .variants(1)
      .addChapterToWorkBranch(
        chapterBranchId: chapterTwo.id,
        chapterRevision: chapterTwo.revisions.single,
        token: fixture.token,
        existing: before,
      );
  Future<BookWorkStoryIndex> within(BookWorkBranch work, int until) =>
      first.workStory(
        work.id,
        work.head!,
        fixture.token,
        firstChapterId: fixture.chapters.first.id,
        lastChapterId: fixture.chapters[until].id,
      );
  final early = await within(current, 0);
  expect(early.notes, hasLength(2));
  expect(early.notes.every((note) => !note.review.conflicting), isTrue);
  expect(early.withoutNotes, 0);
  final expanded = await within(current, 2);
  expect(expanded.notes, hasLength(3));
  expect(expanded.withoutNotes, 1);
  expect(expanded.notes.where((note) => note.review.conflicting), hasLength(2));
  expect(
    expanded.notes
        .singleWhere((note) => note.entry.perspective.isNotEmpty)
        .review
        .conflicting,
    isFalse,
  );

  final original = early.notes
      .singleWhere((note) => note.entry.perspective.isEmpty)
      .entry;
  await first.lockStoryEntry(
    branchId: chapterOne.id,
    revision: revision,
    token: fixture.token,
    id: original.id,
    locked: true,
    expected: original.digest,
  );
  final updated = await first.addChapterToWorkBranch(
    chapterBranchId: chapterOne.id,
    chapterRevision: revision,
    token: fixture.token,
    existing: current,
  );
  expect(updated.count, 3);
  expect(
    (await within(before, 1)).notes.every((note) => !note.entry.locked),
    isTrue,
  );
  expect(
    (await within(
      updated,
      0,
    )).notes.singleWhere((note) => note.entry.id == original.id).entry.locked,
    isTrue,
  );
}

Future<void> _verifyMissingCatalog() async {
  final fixture = await _WorkFixture.save(omit: {1});
  final variants = fixture.variants(0);
  final chapter = await fixture.adopt(0, '第一章改写😀');
  final first = await variants.addChapterToWorkBranch(
    chapterBranchId: chapter.id,
    chapterRevision: chapter.revisions.single,
    token: fixture.token,
    newName: '缺少一章的分支',
  );
  final previous = await variants.workEdition(
    first.id,
    first.head!,
    fixture.token,
  );
  expect(previous.proofs, hasLength(2));
  await expectLater(fixture.export(first), throwsFormatException);
  await fixture.saveText(0, '重新下载的第一章');
  await fixture.saveText(1, '补齐的第二章');
  await expectLater(fixture.export(first), throwsFormatException);

  final complete = await variants.fillMissingWorkCatalog(first, fixture.token);
  expect(complete.count, 2);
  final edition = await variants.workEdition(
    complete.id,
    complete.head!,
    fixture.token,
  );
  expect(edition.proofs, hasLength(3));
  expect(
    edition.proofs,
    containsPair(
      fixture.chapters.first.id,
      previous.proofs![fixture.chapters.first.id],
    ),
  );
  expect(
    await fixture.export(complete),
    contains('第一章改写😀\n\n第二章\n\n补齐的第二章\n\n第三章'),
  );
  await expectLater(
    variants.fillMissingWorkCatalog(first, fixture.token),
    throwsFormatException,
  );
  await expectLater(fixture.export(first), throwsFormatException);
  await _verifyRestoredMissingChapters(fixture, complete);
}

Future<void> _verifyArchivedWork() async {
  final fixture = await _WorkFixture.save();
  final file = await _makeArchivedWork(fixture);
  final original = await file.readAsBytes();
  await fixture.services.books.blockSource(
    bookFixtureSource('work-branch.example'),
  );
  await fixture.services.close();

  final root = await Directory.systemTemp.createTemp('restored-work-');
  final restored = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/local.sqlite')),
  );
  addTearDown(() async {
    await restored.close();
    await root.delete(recursive: true);
  });
  await restored.settings.load();
  await restored.supervision.load();
  final library = restored.books.localBooks;
  final token = CancellationToken();
  final preview = await library.previewArchive(file, token);
  expect(preview.alreadyInLibrary, isFalse);
  expect(preview.work.chapters.map((item) => item.title), [
    '第一章',
    '第二章',
    '第三章',
  ]);
  expect(
    preview.work.chapters.every((item) => item.origin == 'work-branch.example'),
    isTrue,
  );
  expect(await restored.books.store.entry(preview.book), isNull);

  await file.writeAsBytes([
    ...original.take(original.length - 1),
    original.last ^ 1,
  ]);
  await expectLater(
    library.restoreArchive(preview, token),
    throwsFormatException,
  );
  expect(await restored.books.store.savedText(preview.book), isEmpty);
  expect(await restored.books.store.entry(preview.book), isNull);
  await file.writeAsBytes(original);

  final book = await library.restoreArchive(preview, token);
  expect(isArchivedBookWork(book), isTrue);
  final shelf = (await restored.books.store.entry(book))!;
  expect(shelf.chapters.map((item) => item.title), ['第一章', '第二章', '第三章']);
  expect(
    await restored.books.readText(book, shelf.chapters.first, token),
    '第一章原文😊',
  );
  final history = await library.archivedWork(book, () {});
  expect(history.history, hasLength(2));
  final first = history.history.first;
  expect(first.notes.single.locked, isTrue);
  expect(first.notes.single.content, '仍然活着');
  expect(
    await library.archivedText(book, history, first.original, () {}),
    '第一章原文😊',
  );
  expect(
    await library.archivedText(book, history, first.modified, () {}),
    '第一种改写',
  );
  expect(
    await library.archivedText(
      book,
      history,
      history.history.last.modified,
      () {},
    ),
    '第二种改写',
  );
  expect(
    await restored.books.store.provenText(book, shelf.chapters.first),
    isNull,
  );
  await expectLater(
    BookReadingSnapshotReader(
      restored.books,
    ).read(book, shelf.chapters.first, token),
    throwsFormatException,
  );
  final duplicate = await library.previewArchive(file, token);
  expect(duplicate.alreadyInLibrary, isTrue);
  expect((await library.restoreArchive(duplicate, token)).id, book.id);
  expect(
    (await restored.books.store.shelf()).where(
      (item) => item.book.id == book.id,
    ),
    hasLength(1),
  );
}

Future<void> _checkArchiveReader(WidgetTester tester, bool multiple) async {
  final file = (await tester.runAsync(() async {
    final source = await _WorkFixture.save();
    final file = await _makeArchivedWork(
      source,
      multiple: multiple,
      withScopedNotes: true,
    );
    await source.services.close();
    if (multiple) await _expectSharedArchive(file);
    return file;
  }))!;
  final destination = MobileAppFixture();
  await tester.runAsync(destination.initialize);
  await tester.runAsync(destination.services.books.ensureCatalog);
  await tester.runAsync(destination.services.books.ensureSourceRiskLoaded);
  addTearDown(() => destination.finish(tester));
  final selector = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _ArchiveOpenPicker(
    file.path,
    '${destination.directory.path}/selected.md',
  );
  addTearDown(() => FileSelectorPlatform.instance = selector);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: BooksPage(
          services: destination.services,
          kind: BookKind.text,
          initialTab: 1,
        ),
      ),
    ),
  );
  final import = find.byTooltip('导入图书或作品包').hitTestable();
  await destination.waitFor(tester, () => import.evaluate().isNotEmpty);
  await tester.tap(import);
  final restore = find.widgetWithText(FilledButton, '恢复作品');
  await destination.waitFor(tester, () => restore.evaluate().isNotEmpty);
  expect(find.text('3 章，按章节组装'), findsOneWidget);
  if (multiple) {
    expect(find.text('4 条分支'), findsOneWidget);
    expect(find.text('3 个历史版本'), findsOneWidget);
  }
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  expect(
    await tester.runAsync(destination.services.books.store.shelf),
    isEmpty,
  );
  await tester.tap(import);
  await destination.waitFor(tester, () => restore.evaluate().isNotEmpty);
  await tester.tap(restore);
  await destination.waitFor(
    tester,
    () => find.byType(BookDetailPage).evaluate().isNotEmpty,
  );
  final read = find.text('开始阅读').hitTestable();
  await destination.waitFor(tester, () => read.evaluate().isNotEmpty);
  await tester.tap(read);
  await destination.waitFor(
    tester,
    () => find.byType(BookReaderPage).evaluate().isNotEmpty,
  );
  await _openArchiveHistory(tester, destination);
  if (multiple) await _chooseArchiveBranch(tester, destination, '离线故事线');
  final first = find.widgetWithText(SimpleDialogOption, '版本 1');
  await destination.waitFor(tester, () => first.evaluate().isNotEmpty);
  await tester.tap(first);
  await destination.waitFor(
    tester,
    () => find.text('第一种改写').evaluate().isNotEmpty,
  );
  await tester.tap(find.text('设定与提纲'));
  await tester.pumpAndSettle();
  expect(find.text('阿岚（北门的阿岚） · 存亡'), findsOneWidget);
  expect(find.textContaining('已锁定 · 已核对'), findsOneWidget);
  await _verifyRecoveredStoryScope(tester);
  if (multiple) {
    await _checkAlternateArchive(tester, destination);
  } else {
    await tester.tap(find.widgetWithText(TextButton, '关闭').hitTestable());
    await tester.pumpAndSettle();
    await _readHistoricalArchive(tester, destination);
  }
  expect(tester.takeException(), isNull);
}

Future<void> _verifyRecoveredStoryScope(WidgetTester tester) async {
  final toggle = find.widgetWithText(SwitchListTile, '显示后续生效的设定');
  final later = find.textContaining('最后才公开的旗帜位置。');
  expect(later, findsNothing);
  await tester.tap(toggle);
  await tester.pumpAndSettle();
  expect(later, findsOneWidget);
  await tester.tap(toggle);
  await tester.pumpAndSettle();
  expect(later, findsNothing);
}

Future<void> _readHistoricalArchive(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  final countersEnabled = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = countersEnabled);
  final started = PerformanceCounters.snapshot()['network.started'] ?? 0;
  final read = find.widgetWithText(FilledButton, '阅读此版本').hitTestable();
  await tester.tap(read);
  await fixture.waitFor(tester, () => _reads(tester, '第一种改写'));
  expect(_reads(tester, '第二种改写'), isFalse);
  await tester.tap(find.byTooltip('阅读菜单').hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('章节目录').hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, '第二章').hitTestable());
  await fixture.waitFor(tester, () => _reads(tester, '第二章原文😊'));
  await _saveEditionBookmark(tester, fixture);
  if (Platform.isWindows) await _exportHistoricalEdition(tester, fixture);
  final edition = tester.widget<BookReaderPage>(find.byType(BookReaderPage));
  final work = edition.workReading!;
  final store = work.books.store;
  final records = (await tester.runAsync(
    () async => (
      original: await store.entry(work.book),
      edition: await store.editionPosition(work.book, work.scope),
      notes: await store.annotations(work.book, editionScope: work.scope),
      originalNotes: await store.annotations(work.book),
    ),
  ))!;
  expect(records.original?.last, edition.chapters.first.id);
  expect(records.edition?.chapterId, edition.chapters[1].id);
  expect(records.notes.single['note'], '旧版专用笔记');
  expect(records.originalNotes, isEmpty);
  await tester.pumpAndSettle();
  final editionPage = find.byWidgetPredicate(
    (widget) => widget is BookReaderPage && widget.workReading == work,
  );
  final back = find
      .descendant(of: editionPage, matching: find.byType(BackButton))
      .hitTestable();
  if (back.evaluate().isEmpty) {
    final menu = find
        .descendant(of: editionPage, matching: find.byTooltip('阅读菜单'))
        .hitTestable();
    await tester.tap(menu);
    await tester.pumpAndSettle();
  }
  await fixture.waitFor(tester, () => back.evaluate().isNotEmpty);
  await tester.tap(back);
  await tester.pumpAndSettle();
  expect(editionPage, findsNothing);
  if (read.evaluate().isNotEmpty) {
    await tester.tap(find.widgetWithText(TextButton, '关闭').hitTestable());
    await tester.pumpAndSettle();
  }
  await _openArchiveHistory(tester, fixture);
  final first = find.widgetWithText(SimpleDialogOption, '版本 1').hitTestable();
  await fixture.waitFor(tester, () => first.evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  await tester.tap(first);
  await fixture.waitFor(tester, () => read.evaluate().isNotEmpty);
  await tester.tap(read);
  await fixture.waitFor(tester, () => _reads(tester, '第二章原文😊'));
  await _tryRecoveredCreative(tester, fixture, work);
  await _continueRecoveredBranch(tester, fixture, work);
  expect(PerformanceCounters.snapshot()['network.started'] ?? 0, started);
  work.books.setActiveKinds({});
  await fixture.waitFor(
    tester,
    () => find.text('该阅读模块已停用').evaluate().isNotEmpty,
  );
  expect(find.byType(ReaderViewport), findsNothing);
}

Future<void> _tryRecoveredCreative(
  WidgetTester tester,
  MobileAppFixture fixture,
  BookWorkReading work,
) async {
  const excerpt = '第二章原文😊';
  await tester.pumpAndSettle();
  final viewport = tester.widget<ReaderViewport>(
    find.byWidgetPredicate(
      (widget) => widget is ReaderViewport && widget.text.contains(excerpt),
    ),
  );
  final at = viewport.text.indexOf(excerpt);
  final selection = (start: at, end: at + excerpt.length);
  expect(at, isNonNegative);
  final confirm = find.widgetWithText(FilledButton, '创建创意副本').hitTestable();
  viewport.onReadSelection!(selection);
  await fixture.waitFor(tester, () => confirm.evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  expect(find.text('创建创意副本？'), findsOneWidget);
  await tester.tap(find.text('取消').hitTestable());
  await tester.pumpAndSettle();
  final before = await tester.runAsync(
    () => work.books.store.readBookValue(
      work.book,
      BookCreativeDrafts.storageKey(work.book),
    ),
  );
  expect(before, isNull);
  viewport.onReadSelection!(selection);
  await fixture.waitFor(tester, () => confirm.evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  await tester.tap(confirm);
  final adopt = find.widgetWithText(FilledButton, '采用到分支').hitTestable();
  await fixture.waitFor(tester, () => adopt.evaluate().isNotEmpty);
  await tester.enterText(find.byType(TextField).hitTestable(), '恢复后续写😊');
  await tester.pump();
  await tester.tap(adopt);
  final name = find.widgetWithText(TextField, '全书分支名称').hitTestable();
  await fixture.waitFor(tester, () => name.evaluate().isNotEmpty);
  await tester.enterText(name, '恢复时分出的副本');
  await tester.pump();
  await tester.tap(find.widgetWithText(FilledButton, '创建').hitTestable());
  await fixture.waitFor(
    tester,
    () => find.text('已将改写采用到恢复分支').evaluate().isNotEmpty,
  );
  final saved = await tester.runAsync(
    () => work.books.localBooks.archivedWork(work.book, () {}),
  );
  expect(saved?.branches.last.name, '恢复时分出的副本');
  expect(_reads(tester, excerpt), isTrue);
  await tester.tap(find.widgetWithText(TextButton, '关闭').hitTestable());
  await tester.pumpAndSettle();
}

bool _reads(WidgetTester tester, String text) => tester
    .widgetList<ReaderViewport>(find.byType(ReaderViewport))
    .any((view) => view.text.contains(text));

Future<void> _saveEditionBookmark(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await tester.tap(find.byTooltip('阅读菜单').hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('标注与笔记').hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.text('添加书签或笔记').hitTestable());
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).hitTestable(), '旧版专用笔记');
  await tester.tap(find.widgetWithText(FilledButton, '保存').hitTestable());
  await fixture.waitFor(
    tester,
    () => find.text('已保存书签与笔记').evaluate().isNotEmpty,
  );
}

Future<void> _expectSharedArchive(File file) async {
  await BookWorkArchiveReader.open(file, CancellationToken(), (reader) async {
    final branches = reader.work.branches.toList();
    expect(branches.map((branch) => branch.name), [
      '离线故事线',
      '历史分出的分支',
      '另一分支',
      '空白分支',
    ]);
    expect(identical(branches[0].chapters, branches[1].chapters), isTrue);
    expect(identical(branches[0].chapters, branches[3].chapters), isTrue);
    expect(branches[1].fork, (
      branch: '离线故事线',
      revision: branches[0].history.first.id,
    ));
    expect(branches[3].history, isEmpty);
    expect(reader.references, hasLength(7));
    expect(await reader.text(branches[0].chapters[1].text), '第二章原文😊');
    expect(await reader.text(branches[2].chapters[1].text), '第二章新的底本😊');
  });
}

Future<void> _openArchiveHistory(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  final notes = find.byTooltip('标注与笔记').hitTestable();
  if (notes.evaluate().isEmpty) {
    final menu = find.byTooltip('阅读菜单').hitTestable();
    await fixture.waitFor(tester, () => menu.evaluate().isNotEmpty);
    await tester.tap(menu);
    await fixture.waitFor(tester, () => notes.evaluate().isNotEmpty);
  }
  await tester.tap(notes);
  await tester.pumpAndSettle();
  await tester.tap(find.text('作品包历史'));
}

Future<void> _chooseArchiveBranch(
  WidgetTester tester,
  MobileAppFixture fixture,
  String name,
) async {
  final branch = find.widgetWithText(SimpleDialogOption, name).hitTestable();
  await fixture.waitFor(tester, () => branch.evaluate().isNotEmpty);
  expect(find.text('从「离线故事线」分出'), findsOneWidget);
  await tester.tap(branch);
}

Future<void> _checkAlternateArchive(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  for (var remaining = 2; remaining > 0; remaining--) {
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog).last,
        matching: find.widgetWithText(TextButton, '关闭'),
      ),
    );
    await tester.pumpAndSettle();
  }
  await _openArchiveHistory(tester, fixture);
  await _chooseArchiveBranch(tester, fixture, '另一分支');
  final all = find.text('查看全部章节历史').hitTestable();
  await fixture.waitFor(tester, () => all.evaluate().isNotEmpty);
  final version = find.widgetWithText(SimpleDialogOption, '第二章 · 版本 1');
  expect(version, findsNothing);
  await tester.tap(all);
  await tester.pumpAndSettle();
  await tester.tap(version);
  await fixture.waitFor(
    tester,
    () => find.text('另一分支的第二章').evaluate().isNotEmpty,
  );
  await tester.tap(find.text('原作正文'));
  await tester.pumpAndSettle();
  expect(find.text('第二章新的底本😊'), findsOneWidget);
  await tester.tap(find.text('设定与提纲'));
  await tester.pumpAndSettle();
  expect(find.text('青羽 · 存亡'), findsOneWidget);
  await _readArchiveFromDetail(tester, fixture);
}

Future<void> _readArchiveFromDetail(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  for (var remaining = 2; remaining > 0; remaining--) {
    await tester.tap(find.widgetWithText(TextButton, '关闭').hitTestable());
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byType(BackButton).hitTestable());
  final choose = find.text('阅读分支').hitTestable();
  await fixture.waitFor(tester, () => choose.evaluate().isNotEmpty);
  await tester.tap(choose);
  await _chooseArchiveBranch(tester, fixture, '另一分支');
  final read = find.widgetWithText(FilledButton, '阅读此分支').hitTestable();
  await fixture.waitFor(tester, () => read.evaluate().isNotEmpty);
  await tester.tap(read);
  await fixture.waitFor(tester, () => _reads(tester, '第一章原文😊'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('阅读菜单').hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('下一章').hitTestable());
  await fixture.waitFor(tester, () => _reads(tester, '另一分支的第二章'));
  await tester.tap(find.byTooltip('阅读菜单').hitTestable());
  await tester.pumpAndSettle();
  expect(find.text('另一分支 · 版本 1 · 分支正文'), findsOneWidget);
}

final class _ArchiveOpenPicker extends FileSelectorPlatform {
  _ArchiveOpenPicker(this.path, this.target);
  final String path, target;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile(path);

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async => FileSaveLocation(target);
}

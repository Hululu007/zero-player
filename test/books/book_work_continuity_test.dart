import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_speech_background.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/data/local_book_library.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/book_work_archive.dart';

import '../../test_support/book_archive_output_fixture.dart';
import '../../test_support/book_work_continuity_fixture.dart';
import '../../test_support/mobile_app_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'continuity follows verified base evidence, scoped notes and immutable history',
    () async {
      final app = MobileAppFixture();
      await app.initialize();
      addTearDown(app.dispose);
      final fixture = await BookWorkContinuityFixture.seed(app.services);
      await _verifyStoryEvidence(fixture);
      await _verifyStaleEvidenceRollback(fixture);
      final updated = await _savePlan(fixture);
      final archive = await _writeContinuityPackage(fixture, updated);
      await _verifyDraftAfterBaseComment(fixture, updated);
      await app.dispose();
      await _verifyArchiveRecovery(fixture, archive);
    },
  );
  test(
    'downstream links follow direct and indirect references within scope',
    () async {
      final app = MobileAppFixture();
      await app.initialize();
      addTearDown(app.dispose);
      final fixture = await BookWorkContinuityFixture.seed(app.services);
      final (:first, :funeral, :inheritance, late: _) = fixture.points;
      final reading = await fixture.reading(fixture.rescued);
      final narrow = await reading.storyIndex(funeral, funeral, fixture.token);
      final source = narrow.notes.singleWhere(
        (note) => note.entry.content == BookWorkContinuityFixture.dead,
      );
      expect(
        workStoryImpact(source, narrow).map((row) => row.note.entry.content),
        [BookWorkContinuityFixture.noHeir],
      );
      final broad = await reading.storyIndex(first, inheritance, fixture.token);
      final links = workStoryImpact(source, broad);
      expect(links.map((row) => (row.note.entry.content, row.indirect)), [
        (BookWorkContinuityFixture.noHeir, false),
        (BookWorkContinuityFixture.transfer, true),
      ]);
      expect(links.last.via.entry.id, links.first.note.entry.id);
      final outside = await reading.storyIndex(
        inheritance,
        inheritance,
        fixture.token,
      );
      expect(workStoryImpact(source, outside), isEmpty);
    },
  );
  test(
    'a speech anchor is tied to its work edition even when chapter text matches',
    _verifySpeechEdition,
  );
}

Future<void> _verifySpeechEdition() async {
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  final fixture = await BookWorkContinuityFixture.seed(app.services);
  final chapter = fixture.at(fixture.points.late);
  final older = await fixture.reading(fixture.previous);
  final current = await fixture.reading(fixture.rescued);
  final body = (await older.read(chapter, fixture.token)).body;
  expect((await current.read(chapter, fixture.token)).body, body);
  final anchor = bookSpeechWorkChapter(
    older,
    chapter,
    body,
  ).anchor(chapter.id, 0, body.length);
  expect(
    await readBookSpeechBody(
      app.services.books,
      fixture.book,
      chapter,
      fixture.token,
      older,
      selection: anchor,
    ),
    body,
  );
  await expectLater(
    readBookSpeechBody(
      app.services.books,
      fixture.book,
      chapter,
      fixture.token,
      current,
      selection: anchor,
    ),
    throwsFormatException,
  );
}

Future<void> _verifyStaleEvidenceRollback(
  BookWorkContinuityFixture fixture,
) async {
  final variants = fixture.variants(fixture.points.late);
  final branch = fixture.rescued;
  const unrelated = '上一个版本的正文。';
  final old = workDraftChapter(
    fixture.book.id,
    variants.chapter.id,
    liveWorkReadingScope(branch.id, branch.head!),
    unrelated,
  );
  Future<List<Map<String, Object?>>> records() => fixture.services.db.rows(
    'SELECT key FROM app_meta WHERE key GLOB ? ORDER BY key',
    ['books_variants:${fixture.book.id}:*'],
  );
  final before = await records();
  await expectLater(
    variants.saveWorkStoryEntry(
      expected: branch,
      chapterId: variants.chapter.id,
      token: fixture.token,
      entryDigest: null,
      entry: const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '卷末',
        property: '线索',
        content: '来源已过期。',
      ),
      evidence: old.anchor(variants.chapter.id, 0, unrelated.length),
    ),
    throwsFormatException,
  );
  expect(await records(), before);
  expect(await variants.workBranches(fixture.token), [branch]);
}

Future<void> _verifyStoryEvidence(BookWorkContinuityFixture fixture) async {
  final (:first, :funeral, :inheritance, :late) = fixture.points;
  final token = fixture.token;
  final old = await fixture.reading(fixture.previous);
  final reading = await fixture.reading(fixture.rescued);
  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  try {
    final original = await reading.read(fixture.at(late), token);
    expect(original, (
      body: BookWorkContinuityFixture.lateBody,
      adopted: false,
      stageSummary: null,
    ));
    expect(reading.followsBranchPoint(fixture.at(late)), isTrue);
    expect((await reading.storyIndex(late, late, token)).notes, isEmpty);
    final scoped = (await reading.storyIndex(funeral, funeral, token)).notes;
    expect(scoped.any((note) => note.review.conflicting), isFalse);
    expect(
      scoped.map((note) => note.entry.content),
      isNot(contains(BookWorkContinuityFixture.transfer)),
    );
    final all = (await reading.storyIndex(first, inheritance, token)).notes;
    final funeralEntry = all.singleWhere(
      (note) =>
          note.chapter.id == fixture.at(funeral).id &&
          note.entry.content == BookWorkContinuityFixture.dead,
    );
    expect(funeralEntry.review.conflicting, isTrue);
    expect(
      await reading.storyEvidence(funeralEntry, token),
      BookWorkContinuityFixture.narratorQuote,
    );
    final belief = scoped.singleWhere((note) => note.entry.perspective == '乙');
    expect(belief.review.checked, isTrue);
    expect(
      belief.entry.draftEvidence!.start,
      BookWorkContinuityFixture.funeralBody.lastIndexOf(
        BookWorkContinuityFixture.funeralQuote,
      ),
    );
    expect(
      await reading.storyEvidence(belief, token),
      BookWorkContinuityFixture.funeralQuote,
    );
    final citation = await reading.storyCitation(belief, token);
    expect(citation.chapter.id, fixture.at(funeral).id);
    expect(citation.anchor.start, belief.entry.draftEvidence!.start);
    expect(citation.anchor.quote, BookWorkContinuityFixture.funeralQuote);
    expect(
      await reading.resolveStoryCitation(citation, token),
      BookWorkContinuityFixture.funeralBody,
    );
    expect(
      (await old.read(citation.chapter, token)).body,
      BookWorkContinuityFixture.funeralBody,
    );
    await expectLater(
      old.resolveStoryCitation(citation, token),
      throwsFormatException,
    );
    final transfer = all.singleWhere(
      (note) => note.entry.content == BookWorkContinuityFixture.transfer,
    );
    expect(transfer.review.dependencyNeedsReview, isTrue);
    expect(
      (await old.storyIndex(
        first,
        inheritance,
        token,
      )).notes.every((note) => note.review.checked),
      isTrue,
    );
    expect((await reading.read(fixture.at(funeral), token)).adopted, isFalse);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
  } finally {
    PerformanceCounters.enabled = counters;
  }
}

Future<BookWorkBranch> _savePlan(BookWorkContinuityFixture fixture) async {
  final (:inheritance, :late, first: _, funeral: _) = fixture.points;
  final variants = fixture.variants(inheritance);
  final reading = await fixture.reading(fixture.rescued);
  final story = await reading.storyIndex(1, inheritance, fixture.token);
  final transfer = story.notes
      .singleWhere(
        (note) => note.entry.content == BookWorkContinuityFixture.transfer,
      )
      .entry;
  final body = (await reading.read(variants.chapter, fixture.token)).body;
  final source = workDraftChapter(
    fixture.book.id,
    variants.chapter.id,
    reading.scope,
    body,
  );
  final updated = await variants.saveWorkStoryEntry(
    expected: fixture.rescued,
    chapterId: variants.chapter.id,
    entryDigest: null,
    token: fixture.token,
    evidence: source.anchor(variants.chapter.id, 0, body.length),
    entry: BookStoryEntry(
      kind: BookStoryEntryKind.outline,
      subject: '决定印信流向',
      content: '暂由郡守保管，查明继承资格后交接。',
      activeChapters: (first: inheritance, last: late),
      dependencies: {transfer.id: transfer.digest},
      checked: true,
    ),
  );
  final edition = await variants.workEdition(
    updated.id,
    updated.head!,
    fixture.token,
  );
  expect(edition.baseOnly, {
    fixture.at(fixture.points.funeral).id,
    variants.chapter.id,
  });
  expect(
    (await (await fixture.reading(
      updated,
    )).read(variants.chapter, fixture.token)).adopted,
    isFalse,
  );
  return updated;
}

Future<File> _writeContinuityPackage(
  BookWorkContinuityFixture fixture,
  BookWorkBranch updated,
) async {
  final root = await Directory.systemTemp.createTemp(
    'zero-continuity-package-',
  );
  addTearDown(() => root.delete(recursive: true));
  final file = File('${root.path}/continuity.zpwork');
  await withBookArchiveOutput(
    file,
    (output) => fixture
        .variants(1)
        .backupWorkBranch(
          updated,
          fixture.token,
          visible: () => true,
          output: output,
        ),
  );
  final stream = await file.open();
  try {
    expect((await stream.read(9)).last, 13);
  } finally {
    await stream.close();
  }
  return file;
}

Future<void> _verifyArchiveRecovery(
  BookWorkContinuityFixture fixture,
  File file,
) async {
  final (:inheritance, :funeral, :late, first: _) = fixture.points;
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  final books = app.services.books;
  final library = books.localBooks;
  final book = await library.restoreArchive(
    await library.previewArchive(file, fixture.token),
    fixture.token,
  );
  final work = await library.archivedWork(book, fixture.token.check);
  final recovered = BookWorkReading.fromArchive(
    books: books,
    book: book,
    work: work,
    branch: work.primary,
    version: work.primary.history.length,
  );
  expect(await recovered.read(recovered.chapters[funeral - 1], fixture.token), (
    body: BookWorkContinuityFixture.funeralBody,
    adopted: false,
    stageSummary: null,
  ));
  final notes = await recovered.storyIndex(1, inheritance, fixture.token);
  final plan = notes.notes.singleWhere(
    (note) => note.entry.kind == BookStoryEntryKind.outline,
  );
  expect(plan.entry.activeChapters, (first: inheritance, last: late));
  expect(plan.review.dependencyNeedsReview, isTrue);
  expect(
    await recovered.storyEvidence(plan, fixture.token),
    BookWorkContinuityFixture.inheritBody,
  );
  final proof = notes.notes.singleWhere(
    (note) =>
        note.entry.perspective == '乙' &&
        note.chapter.id == recovered.chapters[funeral - 1].id,
  );
  expect(
    await recovered.storyEvidence(proof, fixture.token),
    BookWorkContinuityFixture.funeralQuote,
  );
}

Future<void> _verifyDraftAfterBaseComment(
  BookWorkContinuityFixture fixture,
  BookWorkBranch branch,
) async {
  final number = fixture.points.funeral;
  final scoped = fixture.variants(number);
  final original = BookWorkContinuityFixture.funeralBody;
  final quote = BookWorkContinuityFixture.narratorQuote;
  final from = original.indexOf(quote);
  final source = workDraftChapter(
    fixture.book.id,
    scoped.chapter.id,
    liveWorkReadingScope(branch.id, branch.head!),
    original,
  );
  final adopted = await scoped.adoptWorkDraft(
    branchId: branch.id,
    edition: branch.head!,
    anchor: source.anchor(scoped.chapter.id, from, from + quote.length),
    draft: '甲的生死仍有疑问',
    token: fixture.token,
  );
  final current = await fixture.reading(adopted);
  expect((await current.read(scoped.chapter, fixture.token)).adopted, isTrue);
  expect(
    (await (await fixture.reading(
      branch,
    )).read(scoped.chapter, fixture.token)).body,
    original,
  );
  final report = await current.storyIndex(number, number, fixture.token);
  final oldNote = report.notes.singleWhere(
    (note) => note.entry.content == BookWorkContinuityFixture.dead,
  );
  expect(oldNote.review.checked, isFalse);
  await expectLater(
    current.storyEvidence(oldNote, fixture.token),
    throwsFormatException,
  );
}

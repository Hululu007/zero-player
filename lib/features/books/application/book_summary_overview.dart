import 'dart:math' as math;

import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_prompt_template.dart';
import '../domain/book_text_version.dart';
import 'book_chapter_summary.dart';
import 'book_reading_assistant.dart';
import 'book_reading_snapshot.dart';
import 'book_summary_overview_plan.dart';
import 'book_summary_source.dart';
import 'book_work_reading.dart';

export 'book_summary_overview_plan.dart';

part 'book_summary_overview_batch.dart';

final class BookSummaryOverview {
  const BookSummaryOverview(this.books, this.chapterSummary, {this.work});
  final BooksRepository books;
  final BookChapterSummary chapterSummary;
  final BookWorkReading? work;

  Future<BookSummaryOverviewPlan> prepare({
    required Book book,
    required BookChapter current,
    required List<BookChapter> catalog,
    required void Function() check,
  }) async {
    check();
    if (work case final edition?) {
      if (edition.book.id != book.id || !identical(edition.books, books)) {
        throw const ContentBlocked();
      }
      return _prepareWork(edition, current);
    }
    final index = catalog.indexWhere((chapter) => chapter.id == current.id);
    final stored = await books.store.entry(book);
    check();
    if (index < 0 ||
        stored == null ||
        stored.catalogOmitted != 0 ||
        stored.chapters.length != catalog.length ||
        !catalog.indexed.every(
          (item) => item.$2.id == stored.chapters[item.$1].id,
        )) {
      throw const FormatException('请先保存完整目录，再生成整书提要');
    }
    final fingerprints = await books.store.provenTextFingerprints(book);
    check();
    final available = <BookSummaryChapter>[];
    for (final (position, chapter) in catalog.indexed) {
      check();
      final fingerprint = fingerprints[chapter.id];
      if (fingerprint == null) continue;
      try {
        books.requireBook(book, chapter);
        available.add((
          chapter: chapter,
          index: position,
          fingerprint: fingerprint,
        ));
      } on ContentBlocked {
        continue;
      }
    }
    return BookSummaryOverviewPlan(
      catalog: stored.chapters,
      current: index,
      chapters: available,
      canDisplayVolume: books.policy.textAllowed,
    );
  }

  BookSummaryOverviewPlan _prepareWork(
    BookWorkReading edition,
    BookChapter current,
  ) {
    if (!supportsWorkSummary(edition) || !edition.allowed) {
      throw const ContentBlocked();
    }
    final index = edition.chapterNumber(current) - 1;
    if (index < 0) throw const FormatException('当前章不在此分支版本的目录中');
    final available = <BookSummaryChapter>[];
    for (final (position, chapter) in edition.chapters.indexed) {
      if (workSummaryProof(edition, chapter) case final proof?) {
        available.add((chapter: chapter, index: position, fingerprint: proof));
      }
    }
    return BookSummaryOverviewPlan(
      catalog: edition.chapters,
      current: index,
      chapters: available,
      canDisplayVolume: books.policy.textAllowed,
    );
  }

  Stream<BookSummaryChapterResult> run({
    required Book book,
    required List<BookSummaryChapter> plan,
    required CancellationToken token,
    required bool Function() allowed,
    required Future<bool> Function() canDispatch,
    required int Function(BookChapter, String) visibleStart,
    BookPromptTemplate? promptTemplate,
  }) async* {
    void require() {
      token.check();
      if (!allowed()) throw const RequestCancelled();
    }

    if (work == null &&
        promptTemplate == null &&
        chapterSummary.assistant.supportsLocalSummaryBatch &&
        !await books.store.isPrivateBook(book.id)) {
      yield* _runLocalBatches(
        book,
        plan,
        token,
        require,
        canDispatch,
        visibleStart,
      );
      return;
    }
    for (final item in plan) {
      require();
      final snapshot = await _availableSnapshot(book, item, token);
      require();
      yield snapshot == null
          ? _unavailableChapter(item)
          : await _summarizeChapter(
              book: book,
              item: item,
              snapshot: snapshot,
              start: visibleStart(item.chapter, snapshot.body),
              token: token,
              allowed: allowed,
              canDispatch: canDispatch,
              promptTemplate: promptTemplate,
            );
    }
  }

  BookSummaryChapterResult _unavailableChapter(BookSummaryChapter item) => (
    chapter: item.chapter,
    number: item.index + 1,
    blocks: 0,
    points: const [],
  );

  Future<BookReadingSnapshot?> _availableSnapshot(
    Book book,
    BookSummaryChapter item,
    CancellationToken token,
  ) async {
    try {
      final snapshot = await readBookSummarySnapshot(
        books,
        book,
        item.chapter,
        token,
        work: work,
      );
      return snapshot.proofFingerprint == item.fingerprint ? snapshot : null;
    } on FormatException {
      return null;
    }
  }

  Future<BookSummaryChapterResult> _summarizeChapter({
    required Book book,
    required BookSummaryChapter item,
    required BookReadingSnapshot snapshot,
    required int start,
    required CancellationToken token,
    required bool Function() allowed,
    required Future<bool> Function() canDispatch,
    required BookPromptTemplate? promptTemplate,
  }) async {
    final segments = snapshot
        .visibleBlocks(BookReadingAssistant.chapterBlockLength, start: start)
        .toList(growable: false);
    final points = <BookSummaryPoint>[];
    if (segments.isNotEmpty) {
      final sampled = bookSummarySample(segments.length, 3).toSet();
      var index = 0;
      await for (final block in chapterSummary.run(
        book: book,
        chapter: item.chapter,
        snapshot: snapshot,
        blocks: segments,
        token: token,
        allowed: allowed,
        canDispatch: canDispatch,
        promptTemplate: promptTemplate,
        work: work,
      )) {
        if (sampled.contains(index)) {
          points.add(
            _summaryPoint(snapshot, segments[index], index, block.text),
          );
        }
        index++;
      }
    }
    token.check();
    if (!allowed()) throw const RequestCancelled();
    return (
      chapter: item.chapter,
      number: item.index + 1,
      blocks: segments.length,
      points: List<BookSummaryPoint>.unmodifiable(points),
    );
  }

  BookSummaryPoint _summaryPoint(
    BookReadingSnapshot snapshot,
    VersionAnchor selection,
    int index,
    String text,
  ) => (
    block: index,
    text: _pointText(text),
    citation: BookSummaryCitation(
      selection,
      proofFingerprint: snapshot.proofFingerprint,
    ),
  );

  String _pointText(String text) {
    const limit = 240;
    if (text.length <= limit) return text;
    final end = versionTextBoundary(text, limit) ? limit : limit - 1;
    return '${text.substring(0, end)}…';
  }
}

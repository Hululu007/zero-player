import '../../settings/domain/book_parallelism.dart';
import 'dart:async';

import '../../../core/network/cancellation_token.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_prompt_template.dart';
import 'book_chapter_translation.dart';
import 'book_translation_glossary.dart';

typedef BookTranslationProgress = ({
  BookChapter chapter,
  int chapterIndex,
  int chapterCount,
  BookTranslationBlock block,
});

typedef _FirstTranslationBlock = ({
  bool ready,
  Object? error,
  StackTrace? stack,
});

final class BookWholeTranslation {
  const BookWholeTranslation(this.books, this.translation);
  final BooksRepository books;
  final BookChapterTranslation translation;

  Future<BookTranslationEstimate> estimate({
    required Book book,
    required List<BookChapter> chapters,
    required String language,
    required CancellationToken token,
    required void Function() check,
    BookGlossarySnapshot? glossary,
    BookPromptTemplate? promptTemplate,
  }) async {
    await _prepare(book, chapters, check);
    return translation.estimate(
      book: book,
      chapters: chapters,
      language: language,
      token: token,
      check: check,
      glossary: glossary,
      promptTemplate: promptTemplate,
    );
  }

  Stream<BookTranslationProgress> run({
    required Book book,
    required List<BookChapter> catalog,
    required String language,
    required CancellationToken token,
    required bool Function() allowed,
    required Future<bool> Function() canDispatch,
    BookGlossarySnapshot? glossary,
    BookPromptTemplate? promptTemplate,
  }) async* {
    void require() {
      token.check();
      if (!allowed()) throw const RequestCancelled();
    }

    final chapters = List<BookChapter>.unmodifiable(catalog);
    require();
    await books.ensureSourceRiskLoaded();
    await books.chapterPolicy.load();
    await books.readingCleanup.load();
    final vault = books.store.vault;
    await vault.ensureLoaded();
    final private = vault.isPrivate(book.id);
    final session = private ? vault.captureSession() : null;
    final sourceLease = books.downloadGuard.lease();
    final displayRules = books.chapterPolicy.displayRevision;
    final cleanup = books.readingCleanup.revision;
    bool current() =>
        allowed() &&
        !token.isCancelled &&
        vault.isPrivate(book.id) == private &&
        books.downloadGuard.lease() == sourceLease &&
        books.chapterPolicy.displayRevision == displayRules &&
        books.readingCleanup.revision == cleanup;
    void validateAccess() {
      require();
      if (!current()) throw const RequestCancelled();
      if (session != null) vault.checkSession(session);
    }

    final fingerprints = await _prepare(book, chapters, validateAccess);
    final terms =
        glossary ??
        await BookTranslationGlossary(books.store).load(book, validateAccess);
    Future<void> validatePlan(int index) async {
      validateAccess();
      if (fingerprints[index] !=
          await books.store.provenTextFingerprint(book, chapters[index])) {
        throw const FormatException('离线章文在任务中发生变化，请重新准备整书翻译');
      }
      validateAccess();
    }

    yield* scheduleOrderedTranslation(
      concurrency: books.parallelism[BookPool.translation],
      chapters: chapters,
      owner: token,
      check: validateAccess,
      validatePlan: validatePlan,
      open: (index, active) => translation.run(
        book: book,
        chapter: chapters[index],
        language: language,
        token: active,
        allowed: current,
        canDispatch: canDispatch,
        validatePlan: () => validatePlan(index),
        glossary: terms,
        promptTemplate: promptTemplate,
      ),
    );
  }

  Future<List<String>> _prepare(
    Book book,
    List<BookChapter> chapters,
    void Function() validateAccess,
  ) => books.store.db.transaction(() async {
    await requireWholeTranslationCatalog(books, book, chapters, validateAccess);
    final fingerprints = <String>[];
    for (final chapter in chapters) {
      validateAccess();
      books.requireBook(book, chapter);
      final fingerprint = await books.store.provenTextFingerprint(
        book,
        chapter,
      );
      if (fingerprint == null) {
        throw const FormatException('请先下载全部章节，再翻译整书');
      }
      fingerprints.add(fingerprint);
    }
    validateAccess();
    return fingerprints;
  });
}

Future<void> requireWholeTranslationCatalog(
  BooksRepository books,
  Book book,
  List<BookChapter> chapters,
  void Function() check, {
  bool exactTitles = false,
}) async {
  check();
  final saved = await books.store.entry(book);
  if (saved == null ||
      saved.catalogOmitted != 0 ||
      chapters.isEmpty ||
      saved.chapters.length != chapters.length ||
      !chapters.indexed.every((part) {
        final stored = saved.chapters[part.$1];
        return part.$2.id == stored.id &&
            (!exactTitles || part.$2.title == stored.title);
      })) {
    throw const FormatException('请先保存完整目录，再翻译整书');
  }
  check();
}

/// Prefetch one block of the second independent chapter and display in order.
Stream<BookTranslationProgress> scheduleOrderedTranslation({
  required List<BookChapter> chapters,
  required CancellationToken owner,
  required void Function() check,
  required Future<void> Function(int) validatePlan,
  required Stream<BookTranslationBlock> Function(int, CancellationToken) open,
  bool Function(int earlier, int later)? canOverlap,
  int concurrency = 2,
  int? approvedChapters,
  int firstChapter = 0,
}) async* {
  final limit = approvedChapters ?? chapters.length;
  for (var start = firstChapter; start < limit;) {
    check();
    var end = start + 1;
    if (concurrency > 1 &&
        end < limit &&
        canOverlap?.call(start, end) != false) {
      end++;
    }
    yield* _orderedChapters(
      chapters: chapters,
      start: start,
      end: end,
      owner: owner,
      validatePlan: validatePlan,
      open: open,
    );
    start = end;
  }
}

Stream<BookTranslationProgress> _orderedChapters({
  required List<BookChapter> chapters,
  required int start,
  required int end,
  required CancellationToken owner,
  required Future<void> Function(int) validatePlan,
  required Stream<BookTranslationBlock> Function(int, CancellationToken) open,
}) async* {
  final token = CancellationToken();
  final detach = owner.listen(token.cancel);
  final jobs =
      <
        ({
          int index,
          StreamIterator<BookTranslationBlock> blocks,
          Future<_FirstTranslationBlock> first,
        })
      >[];
  try {
    for (var index = start; index < end; index++) {
      token.check();
      final blocks = StreamIterator(open(index, token));
      jobs.add((index: index, blocks: blocks, first: _firstBlock(blocks)));
    }
    // Each later chapter can prefetch one block. StreamIterator keeps it
    // paused at that block until the earlier chapter is fully displayed.
    for (final job in jobs) {
      final first = await job.first;
      if (first.error case final error?) {
        Error.throwWithStackTrace(error, first.stack!);
      }
      var ready = first.ready;
      while (ready) {
        token.check();
        await validatePlan(job.index);
        token.check();
        yield (
          chapter: chapters[job.index],
          chapterIndex: job.index,
          chapterCount: chapters.length,
          block: job.blocks.current,
        );
        ready = await job.blocks.moveNext();
      }
    }
  } finally {
    detach();
    try {
      token.cancel();
    } finally {
      await Future.wait(jobs.map((job) => job.blocks.cancel()));
    }
  }
}

Future<_FirstTranslationBlock> _firstBlock(
  StreamIterator<BookTranslationBlock> blocks,
) async {
  try {
    return (ready: await blocks.moveNext(), error: null, stack: null);
  } catch (error, stack) {
    return (ready: false, error: error, stack: stack);
  }
}

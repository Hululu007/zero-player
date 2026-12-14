part of 'book_summary_overview.dart';

extension _BookSummaryOverviewBatch on BookSummaryOverview {
  Stream<BookSummaryChapterResult> _runLocalBatches(
    Book book,
    List<BookSummaryChapter> plan,
    CancellationToken token,
    void Function() require,
    Future<bool> Function() canDispatch,
    int Function(BookChapter, String) visibleStart,
  ) async* {
    const limit = BookReadingSnapshotBatch.chapterLimit;
    await books.ensureSourceRiskLoaded();
    await books.chapterPolicy.load();
    await books.readingCleanup.load();
    for (var start = 0; start < plan.length; start += limit) {
      require();
      final batch = await _summarizeLocalBatch(
        book,
        plan.sublist(start, math.min(start + limit, plan.length)),
        token,
        require,
        canDispatch,
        visibleStart,
      );
      for (final result in batch.results) {
        require();
        yield result;
      }
      if (batch.pauseReason case final message?) throw FormatException(message);
    }
  }

  Future<({List<BookSummaryChapterResult> results, String? pauseReason})>
  _summarizeLocalBatch(
    Book book,
    List<BookSummaryChapter> items,
    CancellationToken token,
    void Function() require,
    Future<bool> Function() canDispatch,
    int Function(BookChapter, String) visibleStart,
  ) {
    final lease = books.downloadGuard.lease();
    final display = books.chapterPolicy.displayRevision;
    final cleanup = books.readingCleanup.revision;
    void requireCurrent() {
      require();
      if (!books.bookAllowed(book) ||
          books.store.vault.isPrivate(book.id) ||
          lease != books.downloadGuard.lease() ||
          display != books.chapterPolicy.displayRevision ||
          cleanup != books.readingCleanup.revision) {
        throw const ContentBlocked('阅读授权或显示规则已变化');
      }
    }

    final db = books.store.db;
    return db.transaction(() async {
      db.beforeCommit(requireCurrent);
      return chapterSummary.assistant.withLocalSummaryBatch(
        store: books.store,
        book: book,
        token: token,
        canDispatch: canDispatch,
        require: requireCurrent,
        run: (batch) async {
          final results = <BookSummaryChapterResult>[];
          final reader = BookReadingSnapshotReader(books);
          await reader.visitPublicBatch(
            book,
            [for (final item in items) item.chapter],
            token,
            requireCurrent,
            (index, snapshot) async {
              if (batch.pauseReason != null) return;
              final result = await _summarizeLocalChapter(
                book,
                items[index],
                snapshot,
                batch,
                requireCurrent,
                visibleStart,
              );
              if (result != null) results.add(result);
            },
          );
          return (results: results, pauseReason: batch.pauseReason);
        },
      );
    });
  }

  Future<BookSummaryChapterResult?> _summarizeLocalChapter(
    Book book,
    BookSummaryChapter item,
    BookReadingSnapshot? snapshot,
    BookLocalSummaryBatch batch,
    void Function() require,
    int Function(BookChapter, String) visibleStart,
  ) async {
    if (snapshot == null || snapshot.proofFingerprint != item.fingerprint) {
      return _unavailableChapter(item);
    }
    final blocks = snapshot
        .visibleBlocks(
          BookReadingAssistant.chapterBlockLength,
          start: visibleStart(item.chapter, snapshot.body),
        )
        .toList(growable: false);
    final replies = await batch.summarize(
      blocks,
      instruction: BookChapterSummary.instruction,
      check: (text) {
        require();
        books.requireBook(book, item.chapter);
        if (!books.policy.textAllowed(text)) throw const ContentBlocked();
      },
    );
    if (replies == null) return null;
    return (
      chapter: item.chapter,
      number: item.index + 1,
      blocks: blocks.length,
      points: List<BookSummaryPoint>.unmodifiable([
        for (final index in bookSummarySample(blocks.length, 3))
          _summaryPoint(snapshot, blocks[index], index, replies[index].text),
      ]),
    );
  }
}

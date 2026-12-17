part of 'books_repository.dart';

extension BookLegadoBatchDownload on BooksRepository {
  int legadoBatchSize(Book book) {
    if (book.kind != BookKind.text || downloadText != null) return 0;
    final entry = _sourceAccess.entry(book.sourceId);
    return entry != null &&
            entry.enabled &&
            entry.source.hasLegadoBatch &&
            entry.rulesReviewed
        ? LegadoContentBatch.maxChapters
        : 0;
  }

  /// Only confirmed source code can return batch content. The caller supplies
  /// catalogue entries, never bodies or proof of origin.
  Future<bool> downloadLegadoBatch(
    Book book,
    List<BookChapter> chapters,
    CancellationToken token,
    BookDownloadSourceHealth health,
    void Function(BookChapter, ChapterContentBlocked?) finished,
  ) async {
    token.check();
    await ensureSourceRiskLoaded();
    await chapterPolicy.load();
    if (chapters.isEmpty ||
        chapters.length > legadoBatchSize(book) ||
        chapters.any(BookLatestAggregation.isAggregated)) {
      return false;
    }
    final lease = downloadGuard.lease();
    final entry = _sourceAccess.entry(book.sourceId)!;
    final source = entry.source;
    final fingerprint = bookDownloadSourceFingerprint(source);
    final evidence = <String, BookDownloadEvidence>{};

    void check() {
      token.check();
      final current = _sourceAccess.entry(book.sourceId);
      if (lease != downloadGuard.lease() ||
          current == null ||
          !current.enabled ||
          !current.rulesReviewed ||
          bookDownloadSourceFingerprint(current.source) != fingerprint) {
        throw const ContentBlocked('批量下载授权或书源已变化');
      }
    }

    await waitForBookSource(health, source.id, token);
    if (health.unavailable(source.id) case final error?) throw error;
    for (final chapter in chapters) {
      check();
      requireBook(book, chapter);
      if (evidence.containsKey(chapter.id)) return false;
      final snapshot = await downloadGuard.captureRequest(
        book,
        chapter,
        book,
        chapter,
      );
      check();
      if (snapshot.lease != lease ||
          snapshot.evidence.originFingerprint != fingerprint) {
        throw const ContentBlocked();
      }
      requireDownloadEvidence(snapshot.evidence);
      evidence[chapter.id] = snapshot.evidence;
    }

    final Map<String, String> bodies;
    try {
      bodies = await _withBookRequestGuard(source, book, token, (
        active,
        guard,
      ) async {
        check();
        if (guard == null) throw const ContentBlocked();
        return client.legadoBatch(
          source,
          book,
          [for (final item in chapters) item.forDownload()],
          active,
          requestGuard: (target, reference) {
            check();
            guard(target, reference);
          },
        );
      }, invalidationIsBlocked: true);
    } on RemoteFailure catch (error) {
      check();
      final refusal = health.failed(source.id, error);
      if (refusal != null) throw refusal;
      return false;
    } on FormatException {
      check();
      return false;
    }
    check();
    if (bodies.isEmpty) return false;
    for (final chapter in chapters) {
      final body = bodies[chapter.id];
      if (body == null) continue;
      final proof = evidence[chapter.id]!;
      void authorize() {
        check();
        requireBook(book, chapter);
        requireDownloadEvidence(proof);
      }

      try {
        authorize();
        await _downloadTextChapter(
          source,
          book,
          chapter,
          book,
          chapter,
          proof,
          token,
          authorize,
          () async {
            authorize();
            await downloadGuard.validate(proof, expected: lease);
            authorize();
          },
          batchBody: body,
        );
        health.succeeded(source.id);
        finished(chapter, null);
      } on ChapterContentBlocked catch (error) {
        // Do not retry filtered content via an ordinary or alternate request.
        check();
        finished(chapter, error);
      }
    }
    return true;
  }
}

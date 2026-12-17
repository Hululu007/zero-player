part of 'books_repository.dart';

extension _BookChapterDownload on BooksRepository {
  Future<void> _downloadChapter(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    List<BookEdition> alternatives = const [],
    List<(Book, BookChapter)> matchedAlternatives = const [],
    bool tryOriginal = true,
    BookDownloadSourceHealth? sourceHealth,
  }) async {
    await ensureSourceRiskLoaded();
    await chapterPolicy.load();
    if (book.kind == BookKind.comic) {
      return _downloadComicWithHealth(book, chapter, token, sourceHealth);
    }
    requireBook(book, chapter);
    if (await _blocked(book.sourceId)) throw const ContentBlocked();
    final aggregated = await BookLatestAggregation(
      store,
      downloadGuard,
    ).origin(book, chapter);
    token.check();
    final candidates = [
      if (tryOriginal && aggregated == null) (book, chapter),
      if (tryOriginal && aggregated != null)
        (aggregated.origin, aggregated.originChapter),
      ...matchedAlternatives,
      for (final edition in alternatives)
        if (matchingChapter(edition.chapters, chapter) case final match?)
          (edition.book, match),
    ];
    Object? last;
    BookDownloadSourceUnavailable? refused;
    for (final (candidate, part) in candidates) {
      token.check();
      final sourceId = candidate.sourceId;
      if (sourceHealth != null) {
        await waitForBookSource(sourceHealth, sourceId, token);
      }
      if (sourceHealth?.unavailable(sourceId) case final unavailable?) {
        refused = unavailable;
        continue;
      }
      try {
        final request = await downloadGuard.captureRequest(
          book,
          chapter,
          candidate,
          part,
        );
        final (:evidence, :source, :lease) = request;
        if (!comicAccess.allowed(source)) throw const ContentBlocked();
        void authorize() {
          token.check();
          if (lease != downloadGuard.lease()) throw const ContentBlocked();
          requireBook(book, chapter);
          if (!identical(book, candidate) || !identical(chapter, part)) {
            requireBook(candidate, part);
          }
          requireDownloadEvidence(evidence);
        }

        Future<void> validate() async {
          authorize();
          await downloadGuard.validate(evidence, expected: lease);
          authorize();
        }

        if (book.kind == BookKind.text) {
          authorize();
          await _downloadTextChapter(
            source,
            book,
            chapter,
            candidate,
            part,
            evidence,
            token,
            authorize,
            validate,
          );
        } else {
          await validate();
          await _guardedAudioDownload(
            source,
            book,
            chapter,
            candidate,
            part,
            evidence,
            token,
            authorize,
            validate,
          );
        }
        sourceHealth?.succeeded(sourceId);
        return;
      } on BookStorageFull {
        rethrow;
      } on ContentBlocked {
        rethrow;
      } on Exception catch (error) {
        token.check();
        if (isSqliteDiskFull(error)) throw const BookStorageFull.disk();
        final refusal = sourceHealth?.failed(sourceId, error);
        if (refusal == null) {
          last = error;
        } else {
          refused = refusal;
        }
      }
    }
    token.check();
    // A refused route is no reason to discard a retryable error from
    // another edition. Subsequent attempts skip the refused route.
    throw last ?? refused ?? const FormatException('没有可用章节');
  }

  Future<void> _downloadComicWithHealth(
    Book book,
    BookChapter chapter,
    CancellationToken token,
    BookDownloadSourceHealth? sourceHealth,
  ) async {
    if (sourceHealth?.unavailable(book.sourceId) case final unavailable?) {
      throw unavailable;
    }
    try {
      await _downloadComic(book, chapter, token);
      sourceHealth?.succeeded(book.sourceId);
      return;
    } on ContentBlocked {
      rethrow;
    } on Exception catch (error) {
      token.check();
      throw sourceHealth?.failed(book.sourceId, error) ?? error;
    }
  }

  Future<String> _readAggregatedText(
    Book book,
    BookChapter chapter,
    CancellationToken token,
  ) async {
    final routing = BookLatestAggregation(store, downloadGuard);
    await routing.origin(book, chapter);
    token.check();
    var saved = await offlineText(book, chapter, token);
    if (saved.body == null) {
      await _downloadChapter(book, chapter, token);
      saved = await offlineText(book, chapter, token);
    }
    token.check();
    return saved.body ?? (throw const FormatException('聚合章节尚未下载成功'));
  }

  Future<void> _downloadTextChapter(
    BookSource source,
    Book book,
    BookChapter chapter,
    Book candidate,
    BookChapter part,
    BookDownloadEvidence evidence,
    CancellationToken token,
    void Function() authorize,
    Future<void> Function() validate, {
    String? batchBody,
  }) async {
    await _withBookRequestGuard(source, candidate, token, (
      active,
      guard,
    ) async {
      // Legacy caches have no origin. Fetch fresh bytes so an old C→B
      // fallback cannot be relabelled as a verified B→A download.
      final freshChapter = part.forDownload();
      var proof = evidence;
      List<BookChapterSegment>? mixed;
      final body =
          batchBody ??
          (downloadText == null
              ? await client.text(
                  source,
                  freshChapter,
                  active,
                  book: candidate,
                  catalogPages: _chapterPages(source, candidate),
                  onContentTitle: (title) =>
                      proof = evidence.withContentTitle(title),
                  onSegments: (segments) => mixed = segments,
                  requestGuard: guard,
                )
              : await downloadText!(source, candidate, freshChapter, active));
      active.check();
      authorize();
      requireDownloadEvidence(proof);
      chapterPolicy.prepare(book, proof.targetChapter, body);
      if (body.trim().isEmpty) throw const FormatException('章节正文为空');
      final segments =
          candidate.sourceId == book.sourceId &&
              mixed != null &&
              !policy.supervision.enabled &&
              mixed!.whereType<BookTextSegment>().every(
                (part) => policy.textAllowed(part.text),
              ) &&
              jsonEncode(mixed).length <= 512 * 1024
          ? mixed!
          : const <BookChapterSegment>[];
      final pictures = segments
          .whereType<BookImageSegment>()
          .where((part) => part.style.isNotEmpty)
          .map((part) => part.address)
          .toSet()
          .toList();
      if (mixed != null &&
          mixed!.whereType<BookTextSegment>().isEmpty &&
          pictures.isEmpty &&
          source.legado != null) {
        throw const FormatException('本章没有可保存的正文或插图');
      }
      void check() {
        active.check();
        authorize();
        requireDownloadEvidence(proof);
        if (pictures.isNotEmpty && policy.supervision.enabled) {
          throw const ContentBlocked();
        }
        for (final address in pictures) {
          guard?.call(address, null);
        }
        chapterPolicy.prepare(book, proof.targetChapter, body);
        if (!segments.whereType<BookTextSegment>().every(
          (part) => policy.textAllowed(part.text),
        )) {
          throw const ContentBlocked();
        }
      }

      // Give each completed response its own event before hashing, filtering
      // and committing. Several fast worker responses can finish in one turn.
      await Future<void>.delayed(Duration.zero);
      active.check();
      // The store validates persisted policy and source revisions in the write
      // transaction. Recheck live permissions and cancellation at commit.
      check();
      final images = pictures.isEmpty
          ? const <Uri, List<int>>{}
          : await _collectChapterImages(book, chapter, pictures, active, guard);
      check();
      await store.saveProvenText(
        book,
        chapter,
        body,
        proof,
        () async {
          active.check();
          await validate();
          check();
        },
        segments: segments,
        illustrations: images,
        checkBeforeCommit: check,
      );
      active.check();
    }, invalidationIsBlocked: true);
  }
}

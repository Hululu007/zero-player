part of 'books_repository.dart';

extension _BookRepositoryText on BooksRepository {
  Future<List<BookChapter>> _withContentTitles(
    Book book,
    List<BookChapter> chapters,
    CancellationToken token,
  ) async {
    final source = _sourceAccess.entry(book.sourceId)?.source;
    final epoch = _contentEpochs[book.sourceId];
    if (epoch == null ||
        source == null ||
        source.legado?.chapterFields['contentTitle']?.isNotEmpty != true) {
      return chapters;
    }
    final titles = await store.savedContentTitles(
      book,
      bookDownloadSourceFingerprint(source),
      epoch,
    );
    token.check();
    if (!bookAllowed(book) ||
        epoch != _contentEpochs[book.sourceId] ||
        !identical(source, _sourceAccess.entry(book.sourceId)?.source)) {
      throw const ContentBlocked();
    }
    if (titles.isEmpty) return chapters;
    return visibleCatalogChapters(
      book,
      chapters.map((chapter) {
        final hint = titles[chapter.id];
        return hint != null && hint.original == chapter.ruleTitle
            ? chapter.withContentTitle(hint.title)
            : chapter;
      }),
    );
  }

  Future<String> _readText(
    Book book,
    BookChapter chapter,
    CancellationToken token, {
    bool offlineOnly = false,
    bool cacheOnly = false,
    void Function(RebuiltPositions)? onPositions,
    void Function(BookChapter)? onResolved,
    void Function(List<BookChapterSegment>)? onSegments,
  }) async {
    token.check();
    if (cacheOnly &&
        (isRebuiltBookChapter(chapter) ||
            BookLatestAggregation.isAggregated(chapter))) {
      throw const FormatException('章节需要重新解析');
    }
    if (book.sourceId != 'local') await ensureSourceRiskLoaded();
    requireBook(book, chapter);
    if (await _blocked(book.sourceId)) throw const ContentBlocked();
    if (isRebuiltBookChapter(chapter)) {
      return BookCatalogRebuild(
        this,
      ).read(book, chapter, token, onPositions: onPositions);
    }
    if (BookLatestAggregation.isAggregated(chapter)) {
      if (!offlineOnly) return _readAggregatedText(book, chapter, token);
      await BookLatestAggregation(store, downloadGuard).origin(book, chapter);
    }
    final saved = await offlineText(book, chapter, token);
    final offline = saved.body;
    if (offlineOnly && (offline == null || offline.trim().isEmpty)) {
      throw const FormatException('本章没有离线正文。请从目录选择已下载章节，或返回详情页下载本章。');
    }
    var body = offline;
    List<BookChapterSegment>? mixed;
    var resolved = chapter;
    void useTitle(String title) => resolved = chapter.withContentTitle(title);
    final pinned = saved.evidence?.targetChapter;
    if (pinned != null &&
        pinned.catalogTitle.isNotEmpty &&
        pinned.ruleTitle == chapter.ruleTitle) {
      useTitle(pinned.title);
    }
    body ??= await store.readingCache(book, chapter, onContentTitle: useTitle);
    final fetched = body == null;
    Future<String> finish(String text, CancellationToken active) async {
      void validate() {
        active.check();
        requireBook(book, resolved);
        requireDownloadEvidence(saved.evidence);
        chapterPolicy.prepare(book, resolved, text);
      }

      validate();
      if (await _blocked(book.sourceId)) throw const ContentBlocked();
      validate();
      if (text.trim().isEmpty) throw const FormatException('章节正文为空');
      if (fetched) {
        try {
          await store.cacheReading(book, resolved, text, validate: validate);
        } on Exception {
          // Cache storage is best effort; policy is checked again below.
        }
        validate();
      }
      if (mixed != null && !policy.supervision.enabled) {
        final parts = mixed!;
        if (parts.whereType<BookTextSegment>().every(
          (part) => policy.textAllowed(part.text),
        )) {
          try {
            await store.cacheMixedReading(
              book,
              chapter,
              parts,
              validate: validate,
            );
          } on Exception {
            // Mixed layout is optional if storage is unavailable.
          }
        }
      }
      validate();
      final prepared = chapterPolicy.prepare(book, resolved, text);
      if (mixed != null &&
          !policy.supervision.enabled &&
          !chapterPolicy.hasOverrides &&
          mixed!.whereType<BookTextSegment>().every(
            (part) => policy.textAllowed(part.text),
          )) {
        onSegments?.call(mixed!);
      }
      onResolved?.call(resolved);
      return prepared;
    }

    if (body != null) return finish(body, token);
    if (cacheOnly) throw const FormatException('章节尚未缓存');
    final source = await _active(book);
    return _withBookRequestGuard(source, book, token, (active, guard) async {
      final fresh = await client.text(
        source,
        chapter,
        active,
        book: book,
        catalogPages: _chapterPages(source, book),
        onContentTitle: useTitle,
        onSegments: (parts) {
          if (!policy.supervision.enabled &&
              parts.whereType<BookImageSegment>().every(
                (part) => !_restrictedBookTarget(source, part.address, null),
              )) {
            mixed = parts;
          }
        },
        requestGuard: guard,
      );
      if (!sourceAllowed(source)) throw const ContentBlocked();
      return finish(fresh, active);
    });
  }
}

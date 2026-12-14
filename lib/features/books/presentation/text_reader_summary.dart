part of 'book_reader_page.dart';

extension _TextReaderSummary on _BookReaderPageState {
  bool get _summaryReady {
    final work = widget.workReading;
    return work == null
        ? _verifiedChapterReady
        : _aiWorkbenchAvailable && supportsWorkSummary(work);
  }

  Future<void> _openChapterSummary({
    bool showSaved = false,
    ({BookPromptTemplate? version})? fromOverview,
  }) async {
    final token = _token;
    final assistant = _books.readingAssistant;
    if (!_summaryReady || token == null || assistant == null) return;
    final work = widget.workReading;
    final allowed = _captureSummaryAccess(token, work);
    final chapter = _chapter;
    final book = widget.book;
    _stopAutomation();
    try {
      final snapshot = await _summarySnapshot(chapter, token, work);
      if (!mounted || !allowed()) return;
      final visible = _chapterPresentation(chapter.title, snapshot.body);
      if (visible.text != _text) throw const FormatException('显示正文已变化，请重新打开章节');
      final blocks = snapshot
          .visibleBlocks(
            BookReadingAssistant.chapterBlockLength,
            start: visible.sourceStart,
          )
          .toList(growable: false);
      if (blocks.isEmpty) throw const FormatException('本章没有可总结的正文');
      final summary = BookChapterSummary(_books, assistant);
      final template = fromOverview == null
          ? await _summaryPrompt(assistant, book, allowed)
          : fromOverview.version;
      if (!mounted || !allowed()) return;
      final anchor = await showBookChapterSummary(
        context,
        chapter: chapter.title,
        version: snapshot.chapter.displayVersion,
        editionLabel: work?.label,
        blocks: blocks.length,
        providerLabel: assistant.provider.label,
        allowed: allowed,
        changes: _excerptChanges,
        showSaved: showSaved,
        run: (caller, cacheOnly, onResult) =>
            withLinkedCancellation(token, caller, (request) async {
              await for (final block in summary.run(
                book: book,
                chapter: chapter,
                snapshot: snapshot,
                blocks: blocks,
                token: request,
                allowed: allowed,
                canDispatch: _canRunLocalSummary,
                cacheOnly: cacheOnly,
                promptTemplate: template,
                work: work,
              )) {
                onResult(block);
              }
            }),
      );
      if (anchor == null || !allowed()) return;
      final current = await _summarySnapshot(chapter, token, work);
      if (!allowed()) return;
      final (start: start, end: end) = current.locate(anchor);
      final offset = visible.bodyStart - visible.sourceStart;
      _endSelectionForTurn();
      _showMatch(TextRange(start: start + offset, end: end + offset));
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && allowed()) _readerNotice(error.message);
    } on Exception {
      if (mounted && allowed()) _readerNotice('暂时无法打开本章摘要');
    }
  }

  Future<BookPromptTemplate?> _summaryPrompt(
    BookReadingAssistant assistant,
    Book book,
    bool Function() allowed,
  ) => assistant.activeTemplate(
    _books.store,
    book,
    BookAssistantPurpose.summary,
    () {
      if (!allowed()) throw const RequestCancelled();
    },
  );

  Future<void> _openBookOverview() async {
    final token = _token;
    final assistant = _books.readingAssistant;
    if (!_summaryReady || token == null || assistant == null) return;
    final work = widget.workReading;
    final readerAllowed = _captureSummaryAccess(token, work);
    final changes = _excerptChanges;
    var expired = false;
    void expire() => expired = true;
    bool allowed() => !expired && readerAllowed();

    final book = widget.book;
    final overview = BookSummaryOverview(
      _books,
      BookChapterSummary(_books, assistant),
      work: work,
    );
    _stopAutomation();
    changes.addListener(expire);
    try {
      final plan = await overview.prepare(
        book: book,
        current: _chapter,
        catalog: List.unmodifiable(_chapters),
        check: () {
          if (!allowed()) throw const RequestCancelled();
        },
      );
      final template = await _summaryPrompt(assistant, book, allowed);
      if (!mounted || !allowed()) return;
      final destination = await showBookSummaryOverview(
        context,
        plan: plan,
        providerLabel: assistant.provider.label,
        editionLabel: work?.label,
        allowed: allowed,
        changes: changes,
        synthesize: _summaryModelAvailable
            ? (scope, caller) => withLinkedCancellation(
                token,
                caller,
                (request) =>
                    _openSummaryModel(scope, request, allowed, changes, work),
              )
            : null,
        validateCitation: (chapter, citation, caller) =>
            withLinkedCancellation(token, caller, (request) async {
              if (!allowed()) throw const RequestCancelled();
              await _readSummaryLocation(chapter, citation, request, work);
              if (!allowed()) throw const RequestCancelled();
            }),
        run: (scope, caller, onChapter) =>
            withLinkedCancellation(token, caller, (request) async {
              await for (final summary in overview.run(
                book: book,
                plan: scope.chapters,
                token: request,
                allowed: allowed,
                canDispatch: _canRunLocalSummary,
                promptTemplate: template,
                visibleStart: (chapter, body) =>
                    _chapterPresentation(chapter.title, body).sourceStart,
              )) {
                onChapter(summary);
              }
            }),
      );
      if (destination == null || !allowed()) return;
      await _openSummaryDestination(
        destination,
        template,
        token,
        work,
        allowed: allowed,
        unchanged: () => !expired,
      );
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && !expired && _summaryReady) {
        _readerNotice(error.message);
      }
    } on Exception {
      if (mounted && !expired && _summaryReady) {
        _readerNotice('暂时无法打开整书提要');
      }
    } finally {
      changes.removeListener(expire);
    }
  }

  Future<bool> _canRunLocalSummary() async {
    if (!_foreground) throw const RequestCancelled();
    return true;
  }

  bool Function() _captureSummaryAccess(
    CancellationToken token,
    BookWorkReading? work,
  ) {
    final allowed = _captureAiAccess(token);
    return () => identical(widget.workReading, work) && allowed();
  }

  Future<BookReadingSnapshot> _summarySnapshot(
    BookChapter chapter,
    CancellationToken token,
    BookWorkReading? work,
  ) => readBookSummarySnapshot(_books, widget.book, chapter, token, work: work);

  Future<({String shown, ReadingRange range})> _readSummaryLocation(
    BookChapter chapter,
    BookSummaryCitation citation,
    CancellationToken token,
    BookWorkReading? work,
  ) async {
    final snapshot = await _summarySnapshot(chapter, token, work);
    if (citation.proofFingerprint != snapshot.proofFingerprint) {
      throw const FormatException('摘要出处已变化，请重新生成提要');
    }
    final anchor = citation.resolve(snapshot.chapter);
    final location = snapshot.locate(anchor);
    final shown = _chapterPresentation(chapter.title, snapshot.body);
    final offset = shown.bodyStart - shown.sourceStart;
    final start = location.start + offset;
    final end = location.end + offset;
    if (start < shown.bodyStart || end > shown.text.length) {
      throw const FormatException('摘要出处已变化，请重新生成提要');
    }
    return (shown: shown.text, range: (start: start, end: end));
  }

  Future<void> _openSummaryDestination(
    BookSummaryDestination destination,
    BookPromptTemplate? template,
    CancellationToken token,
    BookWorkReading? work, {
    required bool Function() allowed,
    required bool Function() unchanged,
  }) async {
    final (:chapter, :citation) = destination;
    final location = citation == null
        ? null
        : await _readSummaryLocation(chapter, citation, token, work);
    if (!allowed()) return;
    var opened = token;
    if (chapter.id != _chapter.id) {
      final opening = _open(
        chapter,
        location: location == null
            ? null
            : readerProgress(0, offset: location.range.start),
        savedTextOnly: true,
      );
      opened = _token!;
      await opening;
    }
    if (!mounted ||
        !unchanged() ||
        opened.isCancelled ||
        !identical(_token, opened) ||
        !_summaryReady ||
        !identical(widget.workReading, work) ||
        _chapter.id != chapter.id) {
      return;
    }
    if (location == null) {
      await _openChapterSummary(
        showSaved: true,
        fromOverview: (version: template),
      );
      return;
    }
    if (location.shown != _text) throw const FormatException('摘要出处显示版本已变化');
    final (:start, :end) = location.range;
    _endSelectionForTurn();
    _showMatch(TextRange(start: start, end: end));
  }
}

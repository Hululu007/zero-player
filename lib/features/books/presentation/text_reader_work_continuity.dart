part of 'book_reader_page.dart';

extension _TextReaderWorkContinuity on _BookReaderPageState {
  bool get _workContinuityReady =>
      _workProvenance != null && _ready && _marksAllowed();

  Widget _readerFooterRight(ReaderPalette palette) {
    final clock = ValueListenableBuilder<DateTime>(
      valueListenable: _minute,
      builder: (context, now, _) => Text(
        _style.status
            ? MaterialLocalizations.of(context).formatTimeOfDay(
                TimeOfDay.fromDateTime(now),
                alwaysUse24HourFormat: true,
              )
            : '',
        textAlign: TextAlign.right,
        maxLines: 1,
        style: TextStyle(
          fontSize: 12,
          color: palette.ink.withValues(alpha: .76),
        ),
      ),
    );
    if (!_workContinuityReady || _selecting) return clock;
    final needsReview =
        widget.workReading?.stageInputsChangedForChapter(_chapter) == true;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Tooltip(
          message: '本章衔接',
          child: TextButton(
            style: TextButton.styleFrom(
              foregroundColor: palette.ink,
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            ),
            onPressed: _openChapterContinuity,
            child: Text(
              needsReview
                  ? '阶段待重审 · $_workProvenance'
                  : _continuityStatus ?? _workProvenance!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 12, height: 1.1),
            ),
          ),
        ),
        if (_style.status) clock,
      ],
    );
  }

  Future<void> _openChapterContinuity([ReadingRange? selection]) async {
    final reading = widget.workReading;
    final token = _token;
    final provenance = _workProvenance;
    if (reading == null ||
        token == null ||
        provenance == null ||
        !_workContinuityReady) {
      return;
    }
    final chapter = _chapter;
    final visible = _text;
    final check = _captureWorkEdit(chapter, visible, token);

    bool allowed() {
      try {
        check(visible);
        return true;
      } on Exception {
        return false;
      }
    }

    try {
      VersionAnchor? evidence;
      if (selection != null) {
        final pinned = (await reading.read(chapter, token)).body;
        check(pinned);
        evidence = _workDraftAnchor(
          reading,
          chapter,
          pinned,
          visible,
          selection,
        );
      }
      if (!mounted || !allowed()) return;
      _stopAutomation();
      var tryChapter = false;
      var configure = false, review = false;
      BookWorkStoryCitation? citation;
      final changed = await showBookWorkChapterContinuity(
        context,
        reading: reading,
        variants: BookChapterVariants(
          _books,
          widget.book,
          chapter,
          stillAllowed: allowed,
          readingProof: reading.readingProof(chapter),
        ),
        token: token,
        allowed: allowed,
        accessChanges: _excerptChanges,
        provenance: provenance.replaceAll('\n', ' · '),
        tryChapter: () => tryChapter = true,
        configureReading:
            _canConfigureReadAlong(reading) && reading.canEditStory
            ? () => configure = true
            : null,
        enabled: _readAlong != null,
        status: _continuityStatus,
        reviewPatch: _continuityPatch == null ? null : () => review = true,
        openEvidence: (source) => citation = source,
        evidence: evidence,
        extractFacts: _workStoryExtractor(reading, evidence, check, visible),
        generateStage: _workStageGenerator(reading, check),
      );
      if (!mounted || !allowed()) return;
      if (configure) {
        await _configureReadAlong();
      } else if (review) {
        await _reviewReadAlong(reading, token, allowed);
      } else if (citation case final source?) {
        await _openStoryCitation(reading, source, token, allowed);
      } else if (changed != null && changed.head != reading.live?.revision) {
        final offset =
            _progress.value.offset ??
            (_progress.value.fraction * visible.length).round();
        _endSelectionForTurn();
        await _openAdoptedWorkDraft(
          chapter,
          changed,
          token,
          allowed,
          offset: offset,
        );
      } else if (tryChapter) {
        await _tryChapterFromContinuity(
          reading,
          chapter,
          token,
          selection,
          check,
        );
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && allowed()) _readerNotice(error.message);
    } on Exception {
      if (mounted && allowed()) _readerNotice('本章衔接暂不可用');
    }
  }

  Future<void> _openStoryCitation(
    BookWorkReading reading,
    BookWorkStoryCitation citation,
    CancellationToken token,
    bool Function() allowed,
  ) async {
    final lease = _books.downloadGuard.lease();
    final display = _books.chapterPolicy.displayRevision;
    final cleanup = _books.readingCleanup.revision;
    final vault = _books.store.vault;
    final private = vault.isPrivate(widget.book.id);
    final session = private ? vault.captureSession() : null;
    final body = await reading.resolveStoryCitation(citation, token);
    if (!mounted || !allowed()) return;
    final chapter = citation.chapter;
    final shown = _chapterPresentation(chapter.title, body);
    final start = citation.anchor.start - shown.sourceStart + shown.bodyStart;
    final end = citation.anchor.end - shown.sourceStart + shown.bodyStart;
    if (start < shown.bodyStart ||
        end > shown.text.length ||
        shown.text.substring(start, end) != citation.anchor.quote) {
      throw const FormatException('这条设定的证据未能定位到当前显示正文');
    }
    _endSelectionForTurn();
    var opened = token;
    if (_chapter.id != chapter.id) {
      final opening = _open(
        chapter,
        location: readerProgress(0, offset: start),
        savedTextOnly: true,
      );
      opened = _token!;
      await opening;
    }
    if (!mounted ||
        opened.isCancelled ||
        !identical(_token, opened) ||
        _chapter.id != chapter.id ||
        !_workContinuityReady ||
        _text != shown.text ||
        lease != _books.downloadGuard.lease() ||
        display != _books.chapterPolicy.displayRevision ||
        cleanup != _books.readingCleanup.revision ||
        private != vault.isPrivate(widget.book.id)) {
      return;
    }
    if (session != null) vault.checkSession(session);
    _showMatch(TextRange(start: start, end: end));
    _readerNotice('已定位设定证据');
  }

  Future<void> _tryChapterFromContinuity(
    BookWorkReading reading,
    BookChapter chapter,
    CancellationToken token,
    ReadingRange? selection,
    void Function(String) check,
  ) async {
    final pinned = (await reading.read(chapter, token)).body;
    check(pinned);
    final shown = _chapterPresentation(chapter.title, pinned);
    if (shown.text != _text || shown.bodyStart == shown.text.length) {
      throw const FormatException('当前位置没有可试写的正文');
    }
    final progress = _progress.value;
    final position =
        progress.offset ?? (progress.fraction * shown.text.length).round();
    final range =
        selection ?? _workParagraphNear(shown.text, shown.bodyStart, position);
    await _openWorkDraft(range);
  }
}

ReadingRange _workParagraphNear(String text, int bodyStart, int position) {
  var start = bodyStart;
  var end = text.length;
  for (final gap in RegExp(r'\r?\n(?:[\t ]*\r?\n)+').allMatches(text, start)) {
    if (gap.start > position) {
      end = gap.start;
      break;
    }
    if (gap.end < text.length) start = gap.end;
  }
  const limit = BookCreativeDrafts.maxTextLength;
  if (end - start > limit) {
    start = (position - limit ~/ 2).clamp(start, end - limit);
    if (!versionTextBoundary(text, start)) start--;
    end = start + limit;
    if (!versionTextBoundary(text, end)) end--;
  }
  return (start: start, end: end);
}

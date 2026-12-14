part of 'book_reader_page.dart';

typedef _DisplayedChapter = ({String text, int bodyStart, int sourceStart});

extension _TextReaderTranslationNavigation on _BookReaderPageState {
  TranslationReaderNavigation? _adoptedTranslationNavigation(
    _DisplayedChapter shown,
    bool Function() allowed,
  ) {
    final digest = _markDigest;
    final section = _index;
    if (digest == null || section < 0) return null;
    bool current() => allowed() && _markDigest == digest && _text == shown.text;
    final store = _marksStorage(current);
    return (
      initialOffset: _sourceTranslationOffset(
        shown,
        _progress.value.offset ?? 0,
      ),
      loadBookmarks: () async => [
        for (final mark in await store.load())
          if (current() &&
              mark.bookmark &&
              _matchesTextMark(mark, section) &&
              _books.policy.textAllowed(mark.quote))
            (
              offset: _sourceTranslationOffset(shown, mark.range.start),
              excerpt: String.fromCharCodes(mark.quote.runes.take(96)),
            ),
      ],
      saveBookmark: (source) =>
          _saveTranslationBookmark(shown, source, digest, section, current),
    );
  }

  Future<void> _saveTranslationBookmark(
    _DisplayedChapter shown,
    ReadingRange source,
    String digest,
    int section,
    bool Function() current,
  ) async {
    final begin = _shownTranslationOffset(shown, source.start);
    final headingBreak = shown.text.indexOf('\n');
    final end = source.end <= shown.sourceStart
        ? (headingBreak < 0 ? shown.text.length : headingBreak)
        : _shownTranslationOffset(shown, source.end);
    var limit = math.min(end, begin + 1200);
    if (!versionTextBoundary(shown.text, limit)) limit--;
    if (limit <= begin || !versionTextBoundary(shown.text, begin)) {
      throw const FormatException('该段原文暂不可定位');
    }
    final quote = shown.text.substring(begin, limit);
    bool allowed() => current() && _books.policy.textAllowed(quote);
    if (!allowed()) throw const ContentBlocked();
    await _marksStorage(allowed).saveBookmark(
      ReadingMark(
        digest: digest,
        section: section,
        range: (start: begin, end: limit),
        quote: quote,
      ),
    );
    if (allowed()) await _reloadTextMarks();
  }

  void _returnFromTranslation(
    _DisplayedChapter shown,
    int offset,
    bool Function() allowed,
  ) {
    final renderedOffset = _shownTranslationOffset(shown, offset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && allowed() && _text == shown.text) {
        _viewport.currentState?.jumpToOffset(renderedOffset);
      }
    });
  }
}

int _sourceTranslationOffset(_DisplayedChapter shown, int offset) =>
    offset < shown.bodyStart ? 0 : shown.sourceStart + offset - shown.bodyStart;

int _shownTranslationOffset(_DisplayedChapter shown, int offset) =>
    offset < shown.sourceStart
    ? 0
    : (offset - shown.sourceStart + shown.bodyStart).clamp(
        0,
        shown.text.length,
      );

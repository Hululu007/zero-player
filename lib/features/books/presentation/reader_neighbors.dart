part of 'book_reader_page.dart';

extension _ReaderNeighbors on _BookReaderPageState {
  bool get _canJoin =>
      _verifiedChapterReady &&
      !widget.offlineOnly &&
      widget.workReading == null &&
      !isRebuiltBookChapter(_chapter) &&
      !_books.store.vault.isPrivate(widget.book.id);

  ReaderNeighbor? _neighbor(int direction) {
    if (!_canJoin || !_canCross(direction)) return null;
    final chapter = _chapters[_index + direction];
    final text = _neighbors[chapter];
    return text == null
        ? null
        : (text: text, titleLength: chapter.title.length);
  }

  Future<void> _prepareNeighbor(
    BookChapter chapter,
    CancellationToken token, [
    String? prepared,
  ]) async {
    bool relevant() =>
        mounted &&
        !token.isCancelled &&
        _foreground &&
        _canJoin &&
        !isRebuiltBookChapter(chapter) &&
        !_neighbors.containsKey(chapter) &&
        [-1, 1].any((d) => _canCross(d) && _chapters[_index + d] == chapter);
    if (!relevant()) return;
    final current = _token;
    try {
      final text =
          prepared ??
          await _books.readText(widget.book, chapter, token, cacheOnly: true);
      if (!relevant() || text.trimLeft().startsWith('[')) return;
      final mixed = await _books.mixedReading(widget.book, chapter, token);
      if (mixed.isNotEmpty || !relevant() || current != _token) return;
      _books.requireBook(widget.book, chapter);
      final body = _cleanText(widget.book, chapter, text);
      _update(
        () => _neighbors[chapter] = _chapterPresentation(
          chapter.title,
          body,
        ).text,
      );
    } on Object {
      // Normal chapter navigation handles unavailable or restricted content.
    }
  }

  bool _enterNeighbor(
    int direction,
    ReaderProgress progress, {
    bool continuous = false,
  }) {
    final neighbor = _neighbor(direction);
    if (neighbor == null || _selection.isNotEmpty || _selecting) return false;
    final old = _chapter;
    final visible = _text;
    final viewport = _viewport;
    final chapter = _chapters[_index + direction];
    _beginChapter(chapter, progress);
    _positions = null;
    _restoringPosition = false;
    _update(() {
      if (continuous) _viewport = viewport;
      _neighbors[old] = visible;
      _text = neighbor.text;
      _loading = false;
      _setTextMarkVersion(chapter);
    });
    _progress.value = progress;
    unawaited(_reloadTextMarks());
    _rememberChapterCatalog(chapter, progress);
    _schedulePreload();
    return true;
  }
}

part of 'book_reader_page.dart';

extension _TextReaderHighlight on _BookReaderPageState {
  void _showMatch(TextRange match) {
    _update(() {
      _highlight = match;
      _controls = false;
    });
    _viewport.currentState?.jumpToOffset(match.start);
    _paperFocus.requestFocus();
  }
}

extension _TextReaderMarks on _BookReaderPageState {
  bool _marksAllowed() =>
      _books.bookAllowed(widget.book) &&
      (widget.workReading?.allowed ?? true) &&
      (!_books.store.vault.isPrivate(widget.book.id) ||
          _books.store.vault.unlocked);

  Listenable get _markPolicy => Listenable.merge([
    _books.policy,
    _books.sourceRiskChanges,
    _books.store.vault,
    _books.readingCleanup,
  ]);

  ReadingMarksStore _marksStorage(bool Function() allowed) => ReadingMarksStore(
    _books.store,
    widget.book,
    allowed,
    editionScope: widget.workReading?.scope,
  );

  void _setTextMarkVersion(BookChapter chapter) {
    _editionMarkDigests.clear();
    _markDigest = _textVersion(chapter, _text);
  }

  String _textVersion(BookChapter chapter, String text) =>
      readingMarkDigest(text, chapter.id, scope: widget.workReading?.scope);

  List<ReadingMark> get _marksOnCurrentText {
    if (_textMarks.isEmpty || _markDigest == null) return const [];
    final section = widget.workReading?.recovered == null ? -1 : _index;
    return [
      for (final mark in _textMarks)
        if (_matchesTextMark(mark, section)) mark,
    ];
  }

  bool _matchesTextMark(ReadingMark mark, int section) {
    final origin = mark.editionOrigin;
    if (origin == null) {
      return mark.digest == _markDigest && mark.matches(_text);
    }
    return _markDigest != null &&
        widget.workReading?.recovered != null &&
        mark.section == section &&
        mark.matches(_text) &&
        mark.digest ==
            _editionMarkDigests.putIfAbsent(
              origin,
              () =>
                  readingMarkDigest(_text, origin.chapter, scope: origin.scope),
            );
  }

  Future<void> _reloadTextMarks() async {
    if (!_marksAllowed()) return;
    final lease = _books.downloadGuard.lease();
    try {
      final marks = await _textMarkStore.load();
      if (mounted && _marksAllowed() && lease == _books.downloadGuard.lease()) {
        _setReadingMarks([
          for (final mark in marks)
            if (_books.policy.textAllowed(mark.quote)) mark,
        ]);
      }
    } on Exception {
      if (mounted) _readerNotice('无法读取标注');
    }
  }

  Future<void> _editTextMark(
    ReadingRange range,
    ReadingMarkStyle? style,
  ) async {
    final digest = _markDigest;
    final section = _index;
    if (!_ready ||
        !_marksAllowed() ||
        digest == null ||
        section < 0 ||
        range.end <= range.start ||
        range.end - range.start > 1200 ||
        !versionTextBoundary(_text, range.start) ||
        !versionTextBoundary(_text, range.end)) {
      return;
    }
    final quote = _text.substring(range.start, range.end);
    if (!_books.policy.textAllowed(quote)) return;
    final lease = _books.downloadGuard.lease();
    bool allowed() =>
        _marksAllowed() &&
        _markDigest == digest &&
        lease == _books.downloadGuard.lease() &&
        _books.policy.textAllowed(quote);
    final draft = ReadingMark(
      digest: digest,
      section: section,
      range: range,
      quote: quote,
    );
    try {
      _stopAutomation();
      final initial =
          _textMarks
              .where(
                (item) =>
                    item.section == section &&
                    item.range == range &&
                    _matchesTextMark(item, section),
              )
              .firstOrNull ??
          draft;
      final mark = style == null
          ? await editReadingMark(
              context,
              initial,
              policy: _markPolicy,
              allowed: allowed,
            )
          : initial.copyWith(style: style);
      if (mounted && mark != null && allowed()) {
        await _marksStorage(allowed).save(mark);
        await _reloadTextMarks();
      }
    } on Exception {
      if (mounted) _readerNotice('无法保存标注');
    }
  }

  Future<void> _openTextMarks() async {
    if (!_ready || !_marksAllowed()) return;
    _stopAutomation();
    final lease = _books.downloadGuard.lease();
    bool allowed() => _marksAllowed() && lease == _books.downloadGuard.lease();
    final store = _marksStorage(allowed);
    final mark = await showReadingMarks(
      context,
      initial: _textMarks
          .where((mark) => _books.policy.textAllowed(mark.quote))
          .toList(),
      save: store.save,
      delete: store.delete,
      location: (mark) => mark.section < _chapters.length
          ? _chapters[mark.section].title
          : '章节不可用',
      policy: _markPolicy,
      allowed: allowed,
    );
    if (!mounted || !allowed()) return;
    await _reloadTextMarks();
    if (!mounted ||
        mark == null ||
        !allowed() ||
        mark.section >= _chapters.length) {
      return;
    }
    final chapter = _chapters[mark.section];
    if (chapter != _chapter) await _open(chapter);
    if (!mounted || !_ready || !allowed()) return;
    if (_chapter != chapter || !_matchesTextMark(mark, _index)) {
      _readerNotice('原文版本已变更，无法定位');
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _ready &&
          allowed() &&
          _chapter == chapter &&
          _matchesTextMark(mark, _index)) {
        _viewport.currentState?.jumpToOffset(mark.range.start);
      }
    });
  }
}

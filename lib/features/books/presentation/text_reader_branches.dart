part of 'book_reader_page.dart';

extension _TextReaderBranches on _BookReaderPageState {
  bool get _chapterVariantsReady =>
      _verifiedChapterReady ||
      widget.workReading == null &&
          supportsLocalTextBranches(widget.book) &&
          _ready &&
          _text.isNotEmpty &&
          _sourceStatus.isEmpty &&
          _marksAllowed();

  Future<bool> _adoptImportedTextDraft(
    BuildContext dialog,
    BookChapter chapter,
    String displayed,
    ReadingRange range,
    String draft,
    CancellationToken token,
  ) async {
    final allowed = _captureChapterAccess(token, allowLocalBranches: true);
    final book = widget.book;
    final snapshot = await BookReadingSnapshotReader(
      _books,
    ).readBranch(book, chapter, token);
    if (!dialog.mounted || !allowed()) return false;
    final rendered = _chapterPresentation(chapter.title, snapshot.body);
    if (rendered.text != displayed ||
        range.start < rendered.bodyStart ||
        range.end > displayed.length) {
      throw const FormatException('显示正文已变化，请重新选择');
    }
    final start = range.start - rendered.bodyStart + rendered.sourceStart;
    final end = range.end - rendered.bodyStart + rendered.sourceStart;
    return adoptBookChapterDraft(
      dialog,
      variants: BookChapterVariants(
        _books,
        book,
        chapter,
        stillAllowed: allowed,
      ),
      anchor: snapshot.anchor(start, end),
      start: start,
      end: end,
      text: draft,
      token: token,
      allowed: allowed,
      accessChanges: _excerptChanges,
    );
  }

  Future<void> _openArchiveHistory() async {
    final token = _token;
    if (token == null || !_ready || !_marksAllowed()) return;
    final book = widget.book;
    final chapter = _chapter;
    final vault = _books.store.vault;
    final private = vault.isPrivate(book.id);
    if (private && !vault.unlocked) return;
    final session = private ? vault.captureSession() : null;
    final lease = _books.downloadGuard.lease();
    bool allowed() {
      if (!mounted ||
          token.isCancelled ||
          !_marksAllowed() ||
          chapter != _chapter ||
          lease != _books.downloadGuard.lease() ||
          private != vault.isPrivate(book.id)) {
        return false;
      }
      if (session == null) return true;
      try {
        vault.checkSession(session);
        return true;
      } on VaultLockedException {
        return false;
      }
    }

    _stopAutomation();
    try {
      await showArchivedBookHistory(
        context,
        books: _books,
        book: book,
        chapter: chapter,
        allowed: allowed,
        accessChanges: _excerptChanges,
        openReading: _readWorkEdition,
      );
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (allowed()) _readerNotice(error.message);
    } on Exception {
      if (allowed()) _readerNotice('作品包历史暂不可用');
    }
  }

  Future<void> _openChapterVersions() async {
    final token = _token;
    if (!_chapterVariantsReady || token == null) return;
    final chapter = _chapter;
    final visible = _captureChapterAccess(token, allowLocalBranches: true);
    final lease = _books.downloadGuard.lease();
    final chapterRules = _books.chapterPolicy.displayRevision;
    final cleanup = _books.readingCleanup.revision;
    bool allowed() =>
        visible() &&
        _books.downloadGuard.lease() == lease &&
        _books.chapterPolicy.displayRevision == chapterRules &&
        _books.readingCleanup.revision == cleanup;

    _stopAutomation();
    try {
      await showBookChapterVersions(
        context,
        variants: BookChapterVariants(
          _books,
          widget.book,
          chapter,
          stillAllowed: allowed,
        ),
        catalog: _chapters,
        token: token,
        allowed: allowed,
        accessChanges: _excerptChanges,
        openReading: _readWorkEdition,
      );
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (allowed()) _readerNotice(error.message);
    } on Exception {
      if (allowed()) _readerNotice('本章版本暂不可用');
    }
  }

  Future<void> _readWorkEdition(
    BuildContext dialog,
    BookWorkReading work, {
    int? offset,
    bool configureReadAlong = false,
  }) async {
    final token = _token;
    _preloader.cancel();
    await _speech?.stopOwned(_speechOwner);
    if (!mounted || !dialog.mounted || token?.isCancelled != false) return;
    await openBookWorkReader(
      dialog,
      work,
      preferred: _chapter,
      offlineChapterIds: widget.offlineChapterIds,
      offset: offset,
      cacheAsRead:
          _cacheAsRead &&
          widget.workReading?.live?.branch == work.live?.branch &&
          work.canEditStory,
      readAlong: _readAlong?.branch == work.live?.branch && work.canEditStory
          ? _readAlong
          : null,
      configureReadAlong: configureReadAlong,
      platform: widget.platform,
    );
    if (mounted && _foreground) _systemUi.apply(_style.immersive);
  }
}

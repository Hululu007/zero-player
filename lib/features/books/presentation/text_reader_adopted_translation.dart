part of 'book_reader_page.dart';

extension _TextReaderAdoptedTranslation on _BookReaderPageState {
  bool get _adoptedTranslationsAvailable =>
      _verifiedChapterReady ||
      ((widget.workReading != null || isArchivedBookWork(widget.book)) &&
          _ready &&
          _text.isNotEmpty &&
          _marksAllowed());

  Future<void> _adoptCurrentTranslation(
    String language,
    List<BookTranslationBlock> blocks,
    CancellationToken caller,
    BookTranslationTask task, {
    void Function()? checkApproval,
  }) async {
    final token = _token;
    if (token == null ||
        !_verifiedChapterReady ||
        task.language != language.trim()) {
      throw const RequestCancelled();
    }
    final chapter = _chapter;
    final allowed = _captureChapterAccess(token);
    await withLinkedCancellation(token, caller, (active) async {
      void check() {
        active.check();
        if (!allowed()) throw const RequestCancelled();
        checkApproval?.call();
      }

      final snapshot = await _visibleTranslationSource(chapter, active, check);
      await BookAdoptedTranslations(_books).adopt(
        book: widget.book,
        chapter: chapter,
        snapshot: snapshot,
        language: language,
        translated: blocks,
        check: check,
        keepProofreading: true,
        settings: task.settings,
      );
    });
  }

  bool Function() _captureAdoptedAccess(
    BookChapter chapter,
    String visible,
    CancellationToken token,
  ) {
    final vault = _books.store.vault;
    final private = vault.isPrivate(widget.book.id);
    final session = private ? vault.captureSession() : null;
    final lease = _books.downloadGuard.lease();
    return () {
      if (!mounted ||
          token.isCancelled ||
          _books.closing ||
          _chapter != chapter ||
          _text != visible ||
          !_adoptedTranslationsAvailable ||
          private != vault.isPrivate(widget.book.id) ||
          _books.downloadGuard.lease() != lease) {
        return false;
      }
      if (session == null) return true;
      try {
        vault.checkSession(session);
        return true;
      } on VaultLockedException {
        return false;
      }
    };
  }

  Future<void> _openAdoptedTranslations() async {
    final token = _token;
    if (token == null || !_adoptedTranslationsAvailable) return;
    final chapter = _chapter;
    final visible = _text;
    final allowed = _captureAdoptedAccess(chapter, visible, token);
    void check() {
      token.check();
      if (!allowed()) throw const RequestCancelled();
    }

    _stopAutomation();
    try {
      final body = await _readAdoptedBody(chapter, token, check);
      check();
      final shown = _chapterPresentation(chapter.title, body);
      if (shown.text != visible) {
        throw const FormatException('正文显示版本已变化，请重新打开本章');
      }
      if (!mounted || !allowed()) return;
      final result = await openAdoptedChapterTranslations(
        context,
        books: _books,
        book: widget.book,
        chapter: chapter,
        body: body,
        lifetime: token,
        accessChanges: _excerptChanges,
        allowed: allowed,
        offerUpdate:
            widget.workReading == null &&
            _verifiedChapterReady &&
            _chapterTranslationAvailable,
        offerOlder:
            widget.workReading == null && !isArchivedBookWork(widget.book),
        navigation: _adoptedTranslationNavigation(shown, allowed),
        readAloud: _adoptedSpeech(chapter, body, allowed),
        readBody: (active, require) =>
            _readAdoptedBody(chapter, active, require),
      );
      if (!allowed()) return;
      if (result?.speech case final speech?) {
        await _continueAdoptedSpeech(speech.language, speech.turn);
      } else if (result?.updateLanguage case final language?) {
        await _openChapterTranslation(initialLanguage: language);
      } else if (result?.sourceOffset case final offset?) {
        _returnFromTranslation(shown, offset, allowed);
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (allowed()) _readerNotice(error.message);
    } on Exception {
      if (allowed()) _readerNotice('此章节的已采用译文暂不可读');
    }
  }

  ReadAdoptedTranslationAloud? _adoptedSpeech(
    BookChapter chapter,
    String body,
    bool Function() allowed,
  ) {
    final createSpeech = _books.readerSpeech;
    if (createSpeech == null || !(Platform.isWindows || Platform.isAndroid)) {
      return null;
    }
    return (dialog, translation, block) => _showAdoptedSpeech(
      dialog,
      chapter,
      (body: body, translation: translation),
      createSpeech,
      allowed,
      initialBlock: block,
    );
  }

  Future<String> _readAdoptedBody(
    BookChapter chapter,
    CancellationToken token,
    void Function() check,
  ) async {
    check();
    final body = await readBookSpeechBody(
      _books,
      widget.book,
      chapter,
      token,
      widget.workReading,
    );
    check();
    return body;
  }

  Future<BookReadingSnapshot> _visibleTranslationSource(
    BookChapter chapter,
    CancellationToken token,
    void Function() check,
  ) async {
    check();
    final snapshot = await BookReadingSnapshotReader(
      _books,
    ).readLocal(widget.book, chapter, token);
    check();
    if (_chapterPresentation(chapter.title, snapshot.body).text != _text) {
      throw const FormatException('正文显示版本已变化，请重新打开本章');
    }
    return snapshot;
  }
}

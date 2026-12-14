part of 'book_reader_page.dart';

extension _TextReaderSpeechChapters on _BookReaderPageState {
  List<Widget> _readerSpeechBars(ReaderPalette palette) => [
    if (_speech case final speech?
        when speech.visible && speech.owns(_speechOwner))
      _readerSpeechControls(speech, palette),
    _modelSpeechContinuationControl(palette),
  ];

  Widget _readerSpeechControls(
    ReaderOfflineSpeech speech,
    ReaderPalette palette,
  ) => ReaderSpeechControls(
    speech,
    palette,
    previousChapter: _speechNeighbor(-1) == null
        ? null
        : () => _crossSpeechChapter(-1),
    nextChapter: _speechNeighbor(1) == null
        ? null
        : () => _crossSpeechChapter(1),
    leavePage: speech.canContinueAway(_speechOwner) && Navigator.canPop(context)
        ? () => leaveWithReaderSpeech(context, speech, _speechOwner)
        : null,
  );

  BookChapter? _speechNeighbor(int direction) {
    final mode = _speechChapterMode;
    if (mode == null ||
        _speechChapterHandoff != null ||
        !_canSpeak ||
        _speechAllowed?.call() != true) {
      return null;
    }
    return _adjacentSpeechChapter(direction);
  }

  BookChapter? _adjacentSpeechChapter(int direction) {
    if (!_canCross(direction)) return null;
    final chapter = _chapters[_index + direction];
    return widget.workReading?.canOpen(chapter) == false ? null : chapter;
  }

  bool Function(CancellationToken?) _captureSpeechChapterAccess(
    CancellationToken handoff,
  ) {
    final vault = _books.store.vault;
    final private = vault.isPrivate(widget.book.id);
    final session = private ? vault.captureSession() : null;
    return (token) {
      if (!mounted ||
          !_foreground ||
          handoff.isCancelled ||
          token == null ||
          token.isCancelled ||
          !identical(_token, token) ||
          !_marksAllowed() ||
          ModalRoute.of(context)?.isCurrent == false ||
          vault.isPrivate(widget.book.id) != private) {
        return false;
      }
      if (session != null) {
        try {
          vault.checkSession(session);
        } on VaultLockedException {
          return false;
        }
      }
      return true;
    };
  }

  Future<void> _crossSpeechChapter(int direction) async {
    final chapter = _speechNeighbor(direction);
    final oldToken = _token;
    final speech = _speech;
    final owner = _speechOwner;
    if (chapter == null ||
        oldToken == null ||
        speech == null ||
        !speech.owns(owner)) {
      return;
    }
    final mode = _speechChapterMode!;
    final voiceOptions = _speechVoiceOptions;
    final paused = speech.status == ReaderSpeechStatus.paused;
    final stopAt = speech.stopAt;
    final handoff = _speechChapterHandoff = CancellationToken();
    final current = _captureSpeechChapterAccess(handoff);

    CancellationToken? opened;
    try {
      _stopAutomation();
      await speech.stopOwned(owner);
      if (!current(oldToken)) return;
      _books.requireBook(widget.book, chapter);
      final loading = _open(
        chapter,
        savedTextOnly: mode == ReaderSpeechMode.configured,
      );
      opened = _token;
      await loading;
      if (!current(opened) || _chapter != chapter || !_ready) return;
      _books.requireBook(widget.book, chapter);
      if (!_canSpeak) {
        _readerNotice('此章节没有可朗读的文字');
        return;
      }
    } on ContentBlocked catch (error) {
      if (current(opened ?? oldToken)) _readerNotice(error.message);
      return;
    } finally {
      if (identical(_speechChapterHandoff, handoff)) {
        _speechChapterHandoff = null;
      }
    }
    await _prepareDisplayedSpeech(
      0,
      chapterMode: mode,
      startPaused: paused,
      stopAt: stopAt,
      voiceOptions: voiceOptions,
    );
  }
}

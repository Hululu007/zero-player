part of 'book_reader_page.dart';

extension _ReaderSession on _BookReaderPageState {
  Future<void> _loadSavedTextChapter(
    BookChapter chapter,
    CancellationToken token,
    ReaderProgress? location,
  ) async {
    final body = await _readAdoptedBody(chapter, token, token.check);
    if (!mounted || token.isCancelled) return;
    if (location != null) _progress.value = location;
    _update(() {
      _text = _chapterPresentation(chapter.title, body).text;
      _setTextMarkVersion(chapter);
      _loading = false;
    });
    unawaited(_reloadTextMarks());
    _rememberChapterCatalog(chapter, _progress.value);
  }

  CancellationToken _beginChapter(
    BookChapter chapter,
    ReaderProgress? location, {
    bool lastImage = false,
  }) {
    _books.onReaderOpened?.call((
      bookId: widget.book.id,
      chapterId: chapter.id,
      edition: widget.workReading?.scope,
    ));
    _imageViewport.currentState?.closePreview();
    _saveTimer?.cancel();
    _saveTimer = null;
    _savePosition();
    _token?.cancel();
    final token = _token = CancellationToken();
    _retryPosition = location;
    _retryLastImage = lastImage;
    _resetChapterView(chapter);
    return token;
  }

  void _policyChanged() {
    _imageViewport.currentState?.closePreview();
    _stopAutomation();
    _preloader.cancel();
    _speechChapterHandoff?.cancel();
    _token?.cancel();
    _endToken?.cancel();
    if (mounted) {
      unawaited(
        _open(
          _chapter,
          resume: true,
          location: _ready ? _progress.value : _retryPosition,
          lastImage: !_ready && _retryLastImage,
        ),
      );
    }
  }

  void _resetChapterView(BookChapter chapter) {
    _update(() {
      _neighbors.clear();
      _chapter = chapter;
      _viewport = GlobalKey();
      _imageViewport = GlobalKey();
      _loading = true;
      _error = null;
      _certificateError = null;
      _blockedChapter = null;
      _text = _selection = _sourceStatus = '';
      _nextModelSpeech = null;
      _speechVoiceOptions = null;
      _workProvenance = null;
      _selecting = false;
      _markDigest = null;
      _images = const [];
      _imageResponses = const {};
      _mixedSegments = null;
      _imageBook = null;
      _imageSourceChapter = null;
      _controls = false;
      _highlight = null;
      _seeking = null;
    });
    _progress.value = readerProgress(0);
  }

  void _advanceAutomatically(double? seconds) {
    if (!_foreground ||
        !_ready ||
        _controls ||
        _configuring ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final viewport = _viewport.currentState;
    if (viewport == null) return;
    if (seconds != null) {
      if (viewport.autoScroll(_style.scrollSpeed * seconds)) return;
      if (_canCross(1)) {
        _cross(1);
      } else {
        _stopAutomation();
      }
      return;
    }
    if (_progress.value.page >= _progress.value.pages && !_canCross(1)) {
      _stopAutomation();
    } else {
      viewport.turn(1);
    }
  }

  void _startAutomation() {
    if (!_foreground || !_ready || _images.isNotEmpty || !_style.autoEnabled) {
      return;
    }
    _resumeAutomation = false;
    _changeAutomation(true);
    _automation.start(
      scroll: _style.mode == ReaderTurnMode.scroll,
      interval: _style.autoSeconds,
    );
  }

  void _restoreAutomation() {
    if (_resumeAutomation) _startAutomation();
  }

  void _stopAutomation({bool preserveResume = false}) {
    if (!preserveResume) _resumeAutomation = false;
    _automation.stop();
    if (_autoRunning && mounted) _changeAutomation(false);
  }
}

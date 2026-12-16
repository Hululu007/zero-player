part of 'book_reader_page.dart';

extension _TextReaderSpeech on _BookReaderPageState {
  bool get _canSpeak =>
      (Platform.isWindows || Platform.isAndroid) &&
      _books.readerSpeech != null &&
      _ready &&
      _text.isNotEmpty &&
      _marksAllowed();

  Future<void> _openSpeechCache() async {
    final token = _token;
    if (!_canSpeak || token == null || token.isCancelled) {
      return;
    }
    final speech = _speech;
    if (speech?.owns(_speechOwner) == true && speech!.visible) {
      _readerNotice('请先停止朗读，再管理本书缓存');
      return;
    }
    final book = widget.book;
    final vault = _books.store.vault;
    final private = vault.isPrivate(book.id);
    await showReaderSpeechCache(
      context,
      cache: _books.speechCache,
      book: book,
      changes: _excerptChanges,
      allowed: () =>
          mounted &&
          !token.isCancelled &&
          _marksAllowed() &&
          vault.isPrivate(book.id) == private,
    );
  }

  Future<void> _quickSpeech() async {
    final token = _token;
    if (!_canSpeak || token == null) return;
    _stopAutomation();
    final current = _captureExcerptAccess(token);
    if (current == null) return;
    final speech = _books.readerSpeech!();
    final options = await showReaderSpeechSetup(context, speech);
    if (!mounted || options == null || !current() || !_canSpeak) return;
    speech.setHighlight(options.highlight);
    speech.setFollow(options.follow);
    await _prepareDisplayedSpeech(
      options.fromStart ? 0 : _progress.value.offset ?? 0,
      stopAt: options.minutes == 0
          ? null
          : DateTime.now().add(Duration(minutes: options.minutes)),
    );
  }

  Future<void> _startSpeech(int offset, [int? end]) =>
      _prepareDisplayedSpeech(offset, end: end);

  Future<void> _prepareDisplayedSpeech(
    int offset, {
    int? end,
    ReaderSpeechMode? chapterMode,
    bool startPaused = false,
    DateTime? stopAt,
    ConfiguredSpeechOptions? voiceOptions,
  }) async {
    final token = _token;
    if (!_canSpeak || token == null || token.isCancelled) return;
    final body = _text;
    final chapter = _chapter;
    final vault = _books.store.vault;
    final private = vault.isPrivate(widget.book.id);
    final session = private ? vault.captureSession() : null;
    bool current() {
      if (!mounted ||
          !_foreground ||
          token.isCancelled ||
          _chapter != chapter ||
          _text != body ||
          !_marksAllowed() ||
          vault.isPrivate(widget.book.id) != private) {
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

    bool allowed() => current() && ModalRoute.of(context)?.isCurrent != false;

    final from = end == null
        ? math.max(offset, _chapter.title.length + 2).clamp(0, body.length)
        : offset;
    if (from >= (end ?? body.length)) {
      _readerNotice('当前位置后没有可朗读的正文');
      return;
    }
    final cache = private ? null : _books.readerLocalSpeech;
    final protocol =
        (chapterMode == null || chapterMode == ReaderSpeechMode.configured) &&
            _configuredReaderSpeechReady
        ? await configuredBookSpeechProtocol(
            _books,
            widget.book,
            token,
            current,
          )
        : null;
    if (!mounted || !allowed()) return;
    final online = <LegadoSpeechEngine>[];
    if (chapterMode == null &&
        !private &&
        widget.workReading == null &&
        !widget.offlineOnly &&
        widget.book.kind == BookKind.text &&
        widget.book.sourceId != 'local' &&
        _books.modelSharingPolicy != null) {
      try {
        final packs = await OnlineBookVoices(_books).installed();
        online.addAll(packs.values.expand((items) => items));
      } on Exception {
        // An unavailable engine catalog must not prevent offline playback.
      }
    }
    if (!mounted || !allowed()) return;
    final mode = await _chooseDisplayedSpeechMode(
      chapterMode,
      cache?.provider.voice.label,
      protocol != null,
      current,
      selected: end != null,
      online: online.isNotEmpty,
    );
    if (!mounted || mode == null || !allowed()) return;
    if (mode == ReaderSpeechMode.online) {
      try {
        final session = await chooseOnlineVoice(
          context,
          _books,
          widget.book,
          chapter,
          online,
          current,
          allowed,
          selected: end != null,
        );
        if (session == null || !session.allowed()) return;
        await _playReaderSpeech(
          body: body,
          from: from,
          end: end,
          access: token,
          allowed: session.allowed,
          prepareClip: session.synthesize,
          maxChunkLength: 32,
          startPaused: startPaused,
          stopAt: stopAt,
        );
      } on FormatException catch (error) {
        if (allowed()) _readerNotice(error.message);
      } on Exception {
        if (allowed()) _readerNotice('暂时无法开始在线朗读');
      }
      return;
    }
    if (mode == ReaderSpeechMode.configured) {
      if (protocol == null) {
        _readerNotice('本章当前没有可用的 AI 朗读配置');
        return;
      }
      await _prepareDisplayedModelSpeech(
        from,
        end,
        token,
        current,
        chunkLength: ConfiguredSpeechSelection.chunkLengthFor(protocol),
        startPaused: startPaused,
        stopAt: stopAt,
        initialOptions: voiceOptions,
      );
      return;
    }
    final local = mode == ReaderSpeechMode.localSynthesis ? cache : null;
    if (mode == ReaderSpeechMode.localSynthesis && local == null) {
      _readerNotice('本机合成朗读暂不可用');
      return;
    }
    final playback = _displayedSpeechPlayback(chapter, body, allowed, local);
    await _playReaderSpeech(
      body: body,
      from: from,
      end: end,
      access: token,
      allowed: allowed,
      prepareClip: playback.clip,
      departure: playback.departure,
      chapterMode: mode,
      startPaused: startPaused,
      stopAt: stopAt,
    );
  }

  ({ReaderSpeechDeparture? departure, PrepareReaderSpeechClip? clip})
  _displayedSpeechPlayback(
    BookChapter chapter,
    String body,
    bool Function() allowed,
    ReaderLocalSpeechCache? local,
  ) {
    if (local == null) {
      return (
        departure: _readerSpeechDeparture(chapter, body, allowed),
        clip: null,
      );
    }
    final version = _textVersion(chapter, body);
    final departure = _readerSpeechDeparture(
      chapter,
      body,
      allowed,
      cached: Platform.isAndroid
          ? prepareBookCachedLocalSpeech(local, _books, widget.book, version)
          : null,
    );
    return (
      departure: departure,
      clip: prepareBookLocalSpeech(
        local,
        _books,
        widget.book,
        version,
        departure?.allowed ?? allowed,
      ),
    );
  }

  Future<ReaderSpeechMode?> _chooseDisplayedSpeechMode(
    ReaderSpeechMode? chapterMode,
    String? voice,
    bool configured,
    bool Function() current, {
    required bool selected,
    required bool online,
  }) async {
    if (chapterMode != null) return chapterMode;
    if (voice == null && !configured && !online) return ReaderSpeechMode.system;
    return chooseReaderSpeechMode(
      context,
      voice: voice,
      configured: configured,
      online: online,
      configuredLabel: selected ? 'AI 朗读选区' : 'AI 朗读当前位置',
      allowed: current,
      accessChanges: _excerptChanges,
    );
  }

  ReaderSpeechDeparture? _readerSpeechDeparture(
    BookChapter chapter,
    String displayed,
    bool Function() allowed, {
    PrepareReaderSpeechCache? cached,
    VersionAnchor? selection,
  }) {
    final work = widget.workReading;
    if (work == null && _sourceStatus.isNotEmpty) return null;
    final books = _books;
    final book = widget.book;
    final digest = versionTextDigest(displayed);
    return ReaderSpeechDeparture(
      allowed,
      (token) => prepareBookSpeechBackground(
        books,
        book,
        chapter,
        token,
        work: work,
        selection: selection,
        matchesSource: (body) =>
            versionTextDigest(_chapterPresentation(chapter.title, body).text) ==
            digest,
      ),
      cached: cached,
    );
  }

  Future<void> _playReaderSpeech({
    required String body,
    required int from,
    int? end,
    required CancellationToken access,
    required bool Function() allowed,
    PrepareReaderSpeechClip? prepareClip,
    ReaderSpeechDeparture? departure,
    ReaderSpeechMode? chapterMode,
    bool startPaused = false,
    DateTime? stopAt,
    int maxChunkLength = 900,
    ConfiguredSpeechOptions? voiceOptions,
    void Function()? onRelease,
    void Function()? onComplete,
  }) async {
    if (!allowed()) {
      onRelease?.call();
      return;
    }
    _speechOwner = access;
    _speechAllowed = allowed;
    _speechChapterMode = chapterMode;
    _speechVoiceOptions = voiceOptions;
    _nextModelSpeech = null;
    if (_speech == null) {
      _speech = _books.readerSpeech!()..addListener(_speechChangeListener);
      _books.store.vault.addListener(_speechAccessListener);
    }
    _stopAutomation();
    _endSelectionForTurn();
    if (_controls) _update(() => _controls = false);
    await _speech!.start(
      body: body,
      start: from,
      end: end,
      allowed: allowed,
      access: access,
      prepareClip: prepareClip,
      departure: departure,
      maxChunkLength: maxChunkLength,
      startPaused: startPaused,
      stopAt: stopAt,
      onRelease: onRelease,
      onComplete: onComplete,
    );
  }

  void _speechAccessChanged() {
    if (_speechAllowed?.call() == false) {
      unawaited(_speech?.stopOwned(_speechOwner));
    }
  }

  void _speechChanged() {
    if (!mounted) return;
    final speech = _speech!;
    final owner = _speechOwner;
    final viewport = _viewport;
    final active =
        speech.status == ReaderSpeechStatus.playing ||
        speech.status == ReaderSpeechStatus.paused;
    final range = speech.owns(owner) && active ? speech.range : null;
    final move =
        range != null &&
        range != _lastSpoken &&
        speech.follow &&
        speech.status == ReaderSpeechStatus.playing;
    _update(() => _lastSpoken = range);
    if (move) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            identical(_viewport, viewport) &&
            identical(_speechOwner, owner) &&
            owner?.isCancelled == false &&
            speech.owns(owner) &&
            _speechAllowed?.call() == true &&
            _lastSpoken == range &&
            speech.follow) {
          viewport.currentState?.jumpToOffset(range.start);
        }
      });
    }
  }
}

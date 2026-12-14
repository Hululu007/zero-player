part of 'book_reader_page.dart';

typedef _ModelSpeechContinuation = ({
  int offset,
  CancellationToken chapter,
  DateTime? stopAt,
  ConfiguredSpeechOptions options,
});

extension _TextReaderModelSpeech on _BookReaderPageState {
  bool get _configuredReaderSpeechReady {
    if (widget.book.kind != BookKind.text ||
        widget.book.sourceId == 'local' ||
        _books.store.vault.isPrivate(widget.book.id) ||
        _images.isNotEmpty) {
      return false;
    }
    final work = widget.workReading;
    return work == null
        ? _verifiedChapterReady
        : work.live != null && _workContinuityReady && work.canOpen(_chapter);
  }

  Widget _modelSpeechContinuationControl(ReaderPalette palette) {
    final next = _nextModelSpeech;
    if (next == null ||
        next.chapter != _token ||
        !_configuredReaderSpeechReady ||
        next.stopAt?.isBefore(DateTime.now()) == true) {
      return const SizedBox.shrink();
    }
    return Material(
      color: palette.paper,
      child: TextButton.icon(
        onPressed: () => _prepareDisplayedSpeech(
          next.offset,
          chapterMode: ReaderSpeechMode.configured,
          stopAt: next.stopAt,
          voiceOptions: next.options,
        ),
        icon: const Icon(Icons.volume_up_outlined),
        label: const Text('AI 朗读下一段'),
      ),
    );
  }

  Future<void> _prepareDisplayedModelSpeech(
    int from,
    int? end,
    CancellationToken chapterToken,
    bool Function() current, {
    required int chunkLength,
    required bool startPaused,
    required DateTime? stopAt,
    ConfiguredSpeechOptions? initialOptions,
  }) async {
    final speech = _books.configuredSpeech;
    final bindings = _books.modelBindings;
    final policy = _books.modelSharingPolicy;
    if (speech == null || bindings == null || policy == null) return;
    final owner = CancellationToken();
    final detach = chapterToken.listen(owner.cancel);
    bool allowed() =>
        !owner.isCancelled && current() && _configuredReaderSpeechReady;
    void check() {
      if (!allowed()) throw const RequestCancelled();
    }

    var handedToPlayer = false;
    try {
      final (excerpt, displayVersion) = await _books.runChapterModelWork(
        owner,
        (request) => _readModelSpeechRange(
          from,
          end,
          chapterToken,
          request,
          allowed,
          chunkLength: chunkLength,
          maxParts: speech.budget.requests,
        ),
      );
      if (!mounted || !allowed()) return;
      _stopAutomation();
      final authorization = BookModelAuthorization.alignedSpeech(
        defaults: bindings,
        policy: policy(),
        store: _books.store,
        book: widget.book,
        speechText: (
          text: excerpt.anchor.quote,
          displayVersion: displayVersion,
        ),
        checkScope: check,
        validateSource: () async {
          await _books.runChapterModelWork(owner, excerpt.validateSource);
        },
      );
      final playback = await prepareBookConfiguredSpeech(
        context,
        speech: speech,
        authorization: authorization,
        chapter: excerpt.chapter.title,
        selectionLabel: widget.workReading == null
            ? '朗读正文'
            : '${widget.workReading!.label} · 朗读正文',
        changes: _excerptChanges,
        allowed: allowed,
        textAllowed: _books.policy.textAllowed,
        canDispatch: _canDispatchReaderTask,
        owner: owner,
        initialOptions: initialOptions,
      );
      if (playback == null || !mounted || !allowed()) return;
      handedToPlayer = true;
      await _playConfiguredSpeech(
        excerpt,
        playback,
        chapterMode: end == null ? ReaderSpeechMode.configured : null,
        startPaused: startPaused,
        stopAt: stopAt,
        onComplete: end == null
            ? _afterSpeechWindow(excerpt, playback.options)
            : null,
      );
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (current()) _readerNotice(error.message);
    } on Exception {
      if (current()) _readerNotice('暂时无法准备当前正文的 AI 朗读');
    } finally {
      detach();
      if (!handedToPlayer) owner.cancel();
    }
  }

  VoidCallback? _afterSpeechWindow(
    _TextExcerpt excerpt,
    ConfiguredSpeechOptions options,
  ) {
    final next = excerpt.visible.end;
    if (_text.substring(next).trim().isEmpty) return null;
    return () => _nextModelSpeech = (
      offset: next,
      chapter: excerpt.token,
      stopAt: _speech?.stopAt,
      options: options,
    );
  }

  Future<(_TextExcerpt, String)> _readModelSpeechRange(
    int from,
    int? selectedEnd,
    CancellationToken chapterToken,
    CancellationToken request,
    bool Function() current, {
    required int chunkLength,
    required int maxParts,
  }) async {
    final chapter = _chapter;
    final visible = _text;
    final work = widget.workReading;
    final book = widget.book;
    final reader = BookReadingSnapshotReader(_books);
    final snapshot = work == null
        ? await reader.readLocal(book, chapter, request)
        : null;
    final body = snapshot?.body ?? (await work!.read(chapter, request)).body;
    if (!current()) throw const RequestCancelled();
    final shown = _chapterPresentation(chapter.title, body);
    if (shown.text != visible) throw const FormatException('正文显示版本已变化，请重新打开章节');

    var start = from;
    if (selectedEnd == null && !versionTextBoundary(visible, start)) start--;
    final end =
        selectedEnd ??
        ConfiguredSpeechSelection.windowEnd(
          visible,
          start,
          maxParts: maxParts,
          chunkLength: chunkLength,
        );
    if (start < shown.bodyStart || end > visible.length || end <= start) {
      throw const FormatException('请选择章节正文中的朗读范围');
    }
    if (end - start > ConfiguredSpeechSelection.maxSelectionLength) {
      throw const FormatException('选区过长，请分段确认 AI 朗读');
    }
    final range = (start: start, end: end);
    final offset = shown.sourceStart - shown.bodyStart;
    final anchor = snapshot == null
        ? bookSpeechWorkChapter(
            work!,
            chapter,
            body,
          ).anchor(chapter.id, start + offset, end + offset)
        : snapshot.chapterAnchor(start + offset, end + offset);
    Future<VersionAnchor> verify([CancellationToken? active]) async {
      final body = await readBookSpeechBody(
        _books,
        book,
        chapter,
        active ?? chapterToken,
        work,
        selection: anchor,
      );
      if (!current()) throw const RequestCancelled();
      if (_chapterPresentation(chapter.title, body).text != visible) {
        throw const FormatException('朗读正文已变化，请重新选择范围');
      }
      return anchor;
    }

    return (
      (
        chapter: chapter,
        anchor: anchor,
        start: start + offset,
        end: end + offset,
        visible: range,
        token: chapterToken,
        current: current,
        validateSource: verify,
      ),
      snapshot?.chapter.displayVersion ?? anchor.displayVersion,
    );
  }
}

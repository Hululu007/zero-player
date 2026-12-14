part of 'book_reader_page.dart';

extension _TextReaderModelSettings on _BookReaderPageState {
  bool get _bookModelSettingsAllowed =>
      _books.modelBindings != null &&
      !_books.store.vault.isPrivate(widget.book.id);

  Future<void> _openBookModelSettings() async {
    final token = _token;
    final defaults = _books.modelBindings;
    if (token == null ||
        defaults == null ||
        !_aiWorkbenchAvailable ||
        !_bookModelSettingsAllowed) {
      return;
    }
    final allowed = _captureAiAccess(token);
    final bindings = defaults.forBook(_books.store, widget.book);
    _stopAutomation();
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(
        builder: (_) => ModelSceneBindingsPage(
          bindings: bindings,
          supervision: _books.policy.supervision,
          allowed: () => allowed() && _bookModelSettingsAllowed,
          accessChanges: _excerptChanges,
        ),
      ),
    );
    if (mounted) await _refreshChapterTranslationProvider();
  }

  Future<bool> _openModelPreflight(
    _TextExcerpt excerpt,
    Listenable changes, {
    ModelScene initialScene = ModelScene.translation,
    bool fixedScene = false,
    BookQuestionThread? questionThread,
  }) async {
    final defaults = _books.modelBindings;
    final policy = _books.modelSharingPolicy;
    if (defaults == null || policy == null || !excerpt.current()) return false;
    final lifetime = CancellationToken();
    var handedToPlayer = false;
    bool allowed() =>
        !lifetime.isCancelled &&
        excerpt.current() &&
        _books.policy.textAllowed(excerpt.anchor.quote);
    final authorization = BookModelAuthorization(
      defaults: defaults,
      policy: policy(),
      store: _books.store,
      book: widget.book,
      selection: excerpt.anchor,
      checkScope: () {
        if (!allowed()) throw const RequestCancelled();
      },
      validateSource: () => withLinkedCancellation(
        lifetime,
        excerpt.token,
        excerpt.validateSource,
      ),
    );
    try {
      final assistant = _books.configuredAssistant;
      final speech = _books.configuredSpeech;
      final plan = await _chooseReaderModel(
        authorization,
        changes,
        allowed,
        chapter: excerpt.chapter.title,
        selectionLength: excerpt.anchor.quote.length,
        initialScene: initialScene,
        fixedScene: fixedScene,
        returningToQuestion: questionThread != null,
      );
      if (plan == null || !allowed() || !mounted) {
        return false;
      }
      void check(String text) {
        if (!allowed() || !_books.policy.textAllowed(text)) {
          throw const ContentBlocked();
        }
      }

      if (plan.scene == ModelScene.speech && speech != null) {
        final selection = speech.open(
          authorization,
          plan,
          check,
          canDispatch: _canDispatchReaderTask,
          cachedTextAllowed: _books.policy.textAllowed,
        );
        final preview = await showBookConfiguredSpeech(
          context,
          selection,
          changes,
        );
        if (preview == null || !mounted || !allowed() || !_foreground) {
          return false;
        }
        final playback = await selection.start(
          preview,
          lifetime,
          changes: changes,
        );
        if (!mounted || !allowed()) return false;
        handedToPlayer = true;
        await _playConfiguredSpeech(excerpt, playback);
        return false;
      }
      if (assistant == null) return false;
      final isQuestion = plan.scene == ModelScene.question;
      final request = assistant.open(
        authorization,
        plan,
        check,
        questionHistory: isQuestion ? const [] : null,
      );
      return await _showReaderModelRequest(
        excerpt,
        request,
        changes,
        questionThread,
      );
    } finally {
      if (!handedToPlayer) lifetime.cancel();
    }
  }

  Future<bool> _showReaderModelRequest(
    _TextExcerpt excerpt,
    BookConfiguredSelection request,
    Listenable changes,
    BookQuestionThread? thread,
  ) async {
    if (request.plan.scene == ModelScene.question) {
      await _showReaderQuestion(
        excerpt,
        request,
        changes,
        thread ?? BookQuestionThread(),
      );
      return false;
    }
    return await showBookConfiguredRequest(
          context,
          request,
          changes,
          canDispatch: request.onlineTranslation
              ? _canDispatchReaderTask
              : null,
        ) ==
        true;
  }

  Future<BookModelPreflight?> _chooseReaderModel(
    BookModelAuthorization authorization,
    Listenable changes,
    bool Function() allowed, {
    required String chapter,
    required int selectionLength,
    required ModelScene initialScene,
    required bool fixedScene,
    required bool returningToQuestion,
    String selectionLabel = '选区原文',
  }) async {
    bool supports(BookModelPreflight plan) =>
        _books.configuredAssistant?.supports(plan) == true ||
        _canSpeak && _books.configuredSpeech?.supports(plan) == true;
    if (returningToQuestion) {
      final current = await authorization.inspect(ModelScene.question);
      if (supports(current)) return current;
    }
    if (!mounted || !allowed()) return null;
    return showBookModelPreflight(
      context,
      authorization: authorization,
      chapter: chapter,
      selectionLength: selectionLength,
      selectionLabel: selectionLabel,
      changes: changes,
      allowed: allowed,
      canPrepare: supports,
      initialScene: initialScene,
      fixedScene: fixedScene,
    );
  }

  Future<void> _showReaderQuestion(
    _TextExcerpt excerpt,
    BookConfiguredSelection request,
    Listenable changes,
    BookQuestionThread thread,
  ) async {
    final citation = await showBookConfiguredQuestion(
      context,
      request,
      changes,
      chapter: excerpt.chapter.title,
      thread: thread,
      canDispatch: _canDispatchReaderTask,
    );
    if (citation == null || !mounted || !excerpt.current()) return;
    await request.revalidate();
    if (!mounted || !excerpt.current()) return;
    final relative = excerpt.anchor.rangeOf(citation);
    final start = excerpt.visible.start + relative.start;
    final end = excerpt.visible.start + relative.end;
    if (end > excerpt.visible.end ||
        end > _text.length ||
        _text.substring(start, end) != citation.quote) {
      throw const FormatException('原文出处已变化，请重新核对');
    }
    _highlightQuestionCitation(TextRange(start: start, end: end), () {
      unawaited(_returnToReaderQuestion(excerpt, changes, thread));
    });
  }

  void _highlightQuestionCitation(
    TextRange match,
    VoidCallback returnToQuestion,
  ) {
    _endSelectionForTurn();
    _showMatch(match);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('已定位本条出处'),
        duration: const Duration(seconds: 10),
        action: SnackBarAction(label: '返回问答', onPressed: returnToQuestion),
      ),
    );
  }

  Future<void> _returnToReaderQuestion(
    _TextExcerpt excerpt,
    Listenable changes,
    BookQuestionThread thread,
  ) async {
    if (!excerpt.current()) return;
    try {
      await _openModelPreflight(
        excerpt,
        changes,
        initialScene: ModelScene.question,
        fixedScene: true,
        questionThread: thread,
      );
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (excerpt.current()) _readerNotice(error.message);
    } on Exception {
      if (excerpt.current()) _readerNotice('阅读问答暂不可用');
    }
  }

  Future<void> _playConfiguredSpeech(
    _TextExcerpt excerpt,
    ConfiguredSpeechPlayback playback, {
    ReaderSpeechMode? chapterMode,
    bool startPaused = false,
    DateTime? stopAt,
    void Function()? onComplete,
  }) async {
    final lifetime = playback.lifetime;
    final detachChapter = excerpt.token.listen(lifetime.cancel);
    lifetime.listen(detachChapter);
    bool allowed() =>
        mounted &&
        _foreground &&
        _canSpeak &&
        playback.allowed() &&
        ModalRoute.of(context)?.isCurrent != false;
    try {
      final range = excerpt.visible;
      final cached = playback.cachedPlayback;
      await _playReaderSpeech(
        body: _text,
        from: range.start,
        end: range.end,
        access: lifetime,
        allowed: allowed,
        prepareClip: playback.prepare,
        departure: cached == null
            ? null
            : _readerSpeechDeparture(
                excerpt.chapter,
                _text,
                allowed,
                cached: cached,
                selection: excerpt.anchor,
              ),
        maxChunkLength: playback.maxChunkLength,
        onRelease: lifetime.cancel,
        chapterMode: chapterMode,
        voiceOptions: playback.options,
        startPaused: startPaused,
        stopAt: stopAt,
        onComplete: onComplete,
      );
    } catch (_) {
      lifetime.cancel();
      rethrow;
    }
  }
}

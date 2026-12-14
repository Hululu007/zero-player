part of 'book_reader_page.dart';

typedef _WorkFactSource = ({
  BookWorkReading reading,
  BookChapter chapter,
  VersionAnchor anchor,
  String visible,
  void Function(String) check,
});

extension _TextReaderWorkStoryCandidates on _BookReaderPageState {
  ExtractWorkStoryFacts? _workStoryExtractor(
    BookWorkReading reading,
    VersionAnchor? anchor,
    void Function(String) check,
    String visible,
  ) {
    if (anchor == null ||
        !reading.canEditStory ||
        anchor.quote.length > BookReadingAssistant.maxQuoteLength) {
      return null;
    }
    final local = _books.readingAssistant;
    final canRunLocally =
        local?.supports(BookAssistantPurpose.storyFacts) == true;
    if (!canRunLocally && !_configuredTrialAvailable(reading)) return null;
    final _WorkFactSource source = (
      reading: reading,
      chapter: _chapter,
      anchor: anchor,
      visible: visible,
      check: check,
    );
    return (context, expected, notes, token) => _extractWorkFacts(
      context,
      source,
      expected,
      notes,
      token,
      local: canRunLocally ? local : null,
    );
  }

  Future<BookWorkBranch?> _extractWorkFacts(
    BuildContext context,
    _WorkFactSource source,
    BookWorkBranch expected,
    List<BookWorkStoryNote> notes,
    CancellationToken token, {
    required BookReadingAssistant? local,
  }) async {
    void check(String text) {
      token.check();
      if (!_foreground) throw const RequestCancelled();
      source.check(text);
    }

    final variants = BookChapterVariants(_books, widget.book, source.chapter);
    Future<void> verify() =>
        _verifyWorkFactSource(source, expected, variants, token, check);

    final authorization = _workFactAuthorization(source, check, verify);
    BookConfiguredSelection? selection;
    bool allowed() {
      try {
        check(source.anchor.quote);
        selection?.check();
        return true;
      } on Exception {
        return false;
      }
    }

    final cancelled = ValueNotifier(false);
    final detach = token.listen(() => cancelled.value = true);
    final changes = Listenable.merge([
      _excerptChanges,
      cancelled,
      if (authorization != null) authorization.policy,
    ]);
    void invalidate() {
      if (!token.isCancelled && !allowed()) token.cancel();
    }

    changes.addListener(invalidate);
    _activeWorkTrial = token;
    try {
      final localSelection = local == null
          ? false
          : authorization == null
          ? true
          : await chooseWorkStoryCandidateProcessor(
              context,
              allowed: allowed,
              accessChanges: changes,
            );
      if (localSelection == null || !context.mounted || !allowed()) return null;
      final String? reply;
      if (localSelection) {
        reply = await _runLocalStoryFacts(local, source, token, check, verify);
      } else if (authorization != null) {
        selection = await _prepareWorkFactModel(
          context,
          source,
          authorization,
          allowed,
          changes,
        );
        if (selection == null || !context.mounted || !allowed()) return null;
        reply = await showBookConfiguredFixedRequest(
          context,
          selection,
          changes,
          input: BookStoryCandidate.instruction,
          canDispatch: _canDispatchReaderTask,
        );
      } else {
        return null;
      }
      if (reply == null || !context.mounted || !allowed()) return null;
      Future<void> revalidate() => selection?.revalidate() ?? verify();
      await revalidate();
      if (!context.mounted || !allowed()) return null;
      return await _reviewAndSaveWorkFacts(
        context,
        source,
        expected,
        notes,
        reply,
        token,
        allowed: allowed,
        changes: changes,
        revalidate: revalidate,
      );
    } finally {
      if (identical(_activeWorkTrial, token)) _activeWorkTrial = null;
      changes.removeListener(invalidate);
      detach();
      cancelled.dispose();
    }
  }

  BookModelAuthorization? _workFactAuthorization(
    _WorkFactSource source,
    void Function(String) check,
    Future<void> Function() verify,
  ) {
    if (!_configuredTrialAvailable(source.reading)) return null;
    return BookModelAuthorization(
      defaults: _books.modelBindings!,
      policy: _books.modelSharingPolicy!(),
      store: _books.store,
      book: widget.book,
      selection: source.anchor,
      checkScope: () => check(source.anchor.quote),
      validateSource: () async {
        await verify();
        return source.anchor;
      },
    );
  }

  Future<void> _verifyWorkFactSource(
    _WorkFactSource source,
    BookWorkBranch expected,
    BookChapterVariants variants,
    CancellationToken token,
    void Function(String) check,
  ) async {
    final anchor = source.anchor;
    check(anchor.quote);
    final active = await variants.editableWorkBranch(
      expected.id,
      expected.head!,
      token,
    );
    if (active != expected) throw const FormatException('分支版本已变化，请重新选择正文');
    final result = await source.reading.read(source.chapter, token);
    final body = result.body;
    check(body);
    if (_chapterPresentation(source.chapter.title, body).text !=
            source.visible ||
        !workDraftChapter(
          widget.book.id,
          source.chapter.id,
          source.reading.scope,
          body,
        ).resolves(anchor)) {
      throw const FormatException('证据选区已变化，请重新选择');
    }
  }

  Future<String> _runLocalStoryFacts(
    BookReadingAssistant assistant,
    _WorkFactSource source,
    CancellationToken token,
    void Function(String) check,
    Future<void> Function() verify,
  ) async {
    const purpose = BookAssistantPurpose.storyFacts;
    final template = await assistant.activeTemplate(
      _books.store,
      widget.book,
      purpose,
      () => check(source.anchor.quote),
    );
    final reply = await assistant.run(
      store: _books.store,
      book: widget.book,
      selection: source.anchor,
      purpose: purpose,
      input: BookStoryCandidate.instruction,
      token: token,
      check: check,
      validateSource: verify,
      promptTemplate: template,
    );
    return reply.text;
  }

  Future<BookConfiguredSelection?> _prepareWorkFactModel(
    BuildContext context,
    _WorkFactSource source,
    BookModelAuthorization authorization,
    bool Function() allowed,
    Listenable changes,
  ) async {
    final assistant = _books.configuredAssistant!;
    final plan = await showBookModelPreflight(
      context,
      authorization: authorization,
      chapter: source.chapter.title,
      selectionLength: source.anchor.quote.length,
      changes: changes,
      allowed: allowed,
      initialScene: ModelScene.memoryReview,
      fixedScene: true,
      canPrepare: (plan) => assistant.supports(plan, extractStoryFacts: true),
    );
    if (plan == null || !context.mounted || !allowed()) return null;
    return assistant.open(
      authorization,
      plan,
      source.check,
      extractStoryFacts: true,
    );
  }

  Future<BookWorkBranch?> _reviewAndSaveWorkFacts(
    BuildContext context,
    _WorkFactSource source,
    BookWorkBranch expected,
    List<BookWorkStoryNote> notes,
    String reply,
    CancellationToken token, {
    required bool Function() allowed,
    required Listenable changes,
    required Future<void> Function() revalidate,
  }) async {
    final candidates = BookStoryCandidate.decode(reply, source.anchor);
    var reviewing = true;
    final watch = _books.store.db.changesFor(const {'app_meta'}).listen((_) {
      if (!reviewing || token.isCancelled) return;
      unawaited(
        revalidate().then<void>(
          (_) {},
          onError: (Object _) {
            if (reviewing) token.cancel();
          },
        ),
      );
    });
    List<BookWorkStoryFact>? chosen;
    try {
      chosen = await showWorkStoryCandidateReview(
        context,
        candidates: candidates,
        notes: notes,
        chapterNumber: source.reading.chapterNumber(source.chapter),
        chapterCount: source.reading.chapters.length,
        allowed: allowed,
        accessChanges: changes,
      );
    } finally {
      reviewing = false;
      await watch.cancel();
    }
    if (chosen == null || chosen.isEmpty || !context.mounted || !allowed()) {
      return null;
    }
    return BookChapterVariants(
      _books,
      widget.book,
      source.chapter,
      stillAllowed: allowed,
    ).addWorkStoryFacts(
      expected: expected,
      facts: chosen,
      token: token,
      revalidate: revalidate,
    );
  }
}

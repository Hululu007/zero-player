part of 'book_reader_page.dart';

typedef _WorkDraftSource = ({
  BookWorkReading? work,
  BookChapter chapter,
  VersionAnchor anchor,
  void Function(String) check,
  Future<void> Function([CancellationToken?]) verifyDisplay,
  CancellationToken token,
});

typedef _ReviewedWorkTrial = ({
  _WorkDraftSource source,
  BookWorkTrialChoice choice,
  void Function(String) check,
  Future<void> Function() verifyMaterial,
  CancellationToken token,
  BookPromptOverride? prompt,
});

extension _TextReaderWorkTrial on _BookReaderPageState {
  bool _configuredTrialAvailable(BookWorkReading? work) =>
      work?.recovered == null &&
      widget.book.sourceId != 'local' &&
      !_books.store.vault.isPrivate(widget.book.id) &&
      _books.modelBindings != null &&
      _books.modelSharingPolicy != null &&
      _books.configuredAssistant != null;

  Future<String?> _runScopedWorkTrial(
    BuildContext dialog,
    _WorkDraftSource source,
    CancellationToken caller,
    Widget Function(Widget) guard, {
    BookAiRewrite? rewrite,
    bool adviceOnly = false,
    String? input,
  }) => withLinkedCancellation(source.token, caller, (token) async {
    final work = source.work;
    final through =
        (work?.chapters ?? _chapters).indexWhere(
          (item) => item.id == source.chapter.id,
        ) +
        1;
    if (through < 1) throw const FormatException('当前章节不在所选版本中');
    final local = _books.readingAssistant;

    void check(String text) {
      token.check();
      if (!_foreground) throw const RequestCancelled();
      source.check(text);
    }

    void invalidate() {
      try {
        check(source.anchor.quote);
      } on Exception {
        token.cancel();
      }
    }

    Future<BookWorkTrialContext> load(
      int start,
      CancellationToken request,
    ) async {
      check(source.anchor.quote);
      final material = await _readWorkTrialMaterial(
        source,
        start,
        through,
        rewrite?.adoptedChapters ?? const [],
        request,
      );
      check(material.json);
      return material;
    }

    final changes = _excerptChanges;
    changes.addListener(invalidate);
    _activeWorkTrial = token;
    try {
      final choice = await _chooseWorkTrial(
        dialog,
        token,
        guard,
        load,
        work: work,
        through: through,
        rewrite: rewrite,
        input: input,
      );
      if (choice == null || !dialog.mounted) return null;
      check(choice.direction);
      Future<void> verifyMaterial() async {
        final current = await load(choice.start, token);
        if (current.json != choice.material.json ||
            current.uncheckedLocked != choice.material.uncheckedLocked) {
          throw const FormatException('试写材料已变化，请重新核对');
        }
      }

      final trial = (
        source: source,
        choice: choice,
        check: check,
        verifyMaterial: verifyMaterial,
        token: token,
        prompt: rewrite?.prompt,
      );
      if (choice.channel == BookWorkTrialChannel.configured) {
        return await _runConfiguredWorkTrial(
          dialog,
          trial,
          changes,
          wholeChapter: rewrite?.wholeChapter == true,
          adviceOnly: adviceOnly,
        );
      }
      if (adviceOnly) {
        return await _completeLocalWorkTrial(
          local!,
          trial,
          choice.direction,
          BookAssistantPurpose.creativeDirections,
        );
      }
      return await _runLocalWorkTrial(dialog, local!, trial, guard);
    } finally {
      if (identical(_activeWorkTrial, token)) _activeWorkTrial = null;
      changes.removeListener(invalidate);
    }
  });

  Future<BookWorkTrialContext> _readWorkTrialMaterial(
    _WorkDraftSource source,
    int start,
    int through,
    List<int> adopted,
    CancellationToken request,
  ) async {
    await source.verifyDisplay(request);
    final work = source.work;
    if (work == null) {
      return BookWorkTrialContext.select(
        (notes: const [], withoutNotes: 1),
        first: through,
        through: through,
        chapterIds: {source.chapter.id},
      );
    }
    final changes = await work.adoptedChanges(adopted, through, request);
    return work.trialContext(start, through, request, adoptedChanges: changes);
  }

  Future<BookWorkTrialChoice?> _chooseWorkTrial(
    BuildContext dialog,
    CancellationToken token,
    Widget Function(Widget) guard,
    Future<BookWorkTrialContext> Function(int, CancellationToken) load, {
    required BookWorkReading? work,
    required int through,
    required BookAiRewrite? rewrite,
    required String? input,
  }) async {
    final configured = _configuredTrialAvailable(work);
    if (rewrite != null) {
      if (!rewrite.local && !configured) {
        throw const FormatException('改写服务不可用，请重新检查本书模型用途');
      }
      if (rewrite.local &&
          _books.readingAssistant?.supports(BookAssistantPurpose.creative) !=
              true) {
        throw const FormatException('本机助手暂时无法改写');
      }
      final first = rewrite.adoptedChapters.contains(through - 1)
          ? through - 1
          : through;
      return (
        channel: rewrite.local
            ? BookWorkTrialChannel.local
            : BookWorkTrialChannel.configured,
        start: first,
        direction: input ?? rewrite.instruction,
        suggestDirections: false,
        material: await load(first, token),
      );
    }
    final local = _books.readingAssistant;
    final canWriteLocally =
        local?.supports(BookAssistantPurpose.creative) == true;
    return showBookWorkTrial(
      dialog,
      currentChapter: through,
      local: canWriteLocally,
      localDirections:
          canWriteLocally &&
          local!.supports(BookAssistantPurpose.creativeDirections),
      configured: configured,
      allowEarlier: work != null,
      lifetime: token,
      guard: guard,
      load: (first, request) => withLinkedCancellation(
        token,
        request,
        (active) => load(first, active),
      ),
    );
  }

  Future<String?> _runLocalWorkTrial(
    BuildContext dialog,
    BookReadingAssistant assistant,
    _ReviewedWorkTrial trial,
    Widget Function(Widget) guard,
  ) async {
    var direction = trial.choice.direction;
    if (trial.choice.suggestDirections) {
      final reply = await _completeLocalWorkTrial(
        assistant,
        trial,
        direction,
        BookAssistantPurpose.creativeDirections,
      );
      trial.token.check();
      if (!dialog.mounted) return null;
      final chosen = await confirmLocalWorkTrialDirection(
        dialog,
        options: BookWorkTrialDirection.decode(reply),
        lifetime: trial.token,
        guard: guard,
      );
      if (chosen == null || !dialog.mounted) return null;
      direction = chosen;
    }
    return _completeLocalWorkTrial(
      assistant,
      trial,
      direction,
      BookAssistantPurpose.creative,
    );
  }

  Future<String> _completeLocalWorkTrial(
    BookReadingAssistant assistant,
    _ReviewedWorkTrial trial,
    String direction,
    BookAssistantPurpose purpose,
  ) async {
    final selection = trial.source.anchor;
    trial.check(direction);
    final template = await assistant.activeTemplate(
      _books.store,
      widget.book,
      purpose,
      () => trial.check(selection.quote),
      selection: purpose == BookAssistantPurpose.creative ? trial.prompt : null,
    );
    final result = await assistant.run(
      store: _books.store,
      book: widget.book,
      selection: selection,
      purpose: purpose,
      input: direction,
      token: trial.token,
      check: trial.check,
      validateSource: trial.verifyMaterial,
      storyContext: trial.choice.material,
      promptTemplate: template,
      beforeDispatch: trial.source.work == null
          ? _requireOriginalTrialNetwork
          : null,
    );
    return result.text;
  }

  Future<String?> _runConfiguredWorkTrial(
    BuildContext dialog,
    _ReviewedWorkTrial trial,
    Listenable changes, {
    bool wholeChapter = false,
    bool adviceOnly = false,
  }) async {
    final (:source, :choice, :check, :verifyMaterial, :token, :prompt) = trial;
    final assistant = _books.configuredAssistant!;
    final authorization = BookModelAuthorization(
      defaults: _books.modelBindings!,
      policy: _books.modelSharingPolicy!(),
      store: _books.store,
      book: widget.book,
      selection: source.anchor,
      checkScope: () => check(source.anchor.quote),
      validateSource: () async {
        await verifyMaterial();
        return source.anchor;
      },
    );
    bool allowed() {
      try {
        check(source.anchor.quote);
        return true;
      } on Exception {
        return false;
      }
    }

    final cancelled = ValueNotifier(false);
    final detach = token.listen(() => cancelled.value = true);
    final updates = Listenable.merge([changes, cancelled]);
    try {
      final plan = await showBookModelPreflight(
        dialog,
        authorization: authorization,
        chapter: source.chapter.title,
        selectionLength: source.anchor.end - source.anchor.start,
        changes: updates,
        allowed: allowed,
        initialScene: ModelScene.rewrite,
        fixedScene: true,
        canPrepare: (plan) =>
            assistant.supports(plan, storyContext: choice.material),
      );
      if (plan == null || !dialog.mounted || !allowed()) return null;
      Future<String?> request(
        String direction, {
        bool suggestions = false,
      }) async {
        check(direction);
        if (!dialog.mounted) return null;
        final selection = assistant.open(
          authorization,
          plan,
          check,
          storyContext: choice.material,
          suggestDirections: suggestions,
          wholeChapterRewrite: !suggestions && wholeChapter,
          rewritePrompt: suggestions ? null : prompt,
        );
        final result = await showBookConfiguredFixedRequest(
          dialog,
          selection,
          updates,
          input: direction,
          canDispatch: _canDispatchReaderTask,
          returnDirections: adviceOnly,
        );
        if (result == null || !dialog.mounted) return null;
        await selection.revalidate();
        check(result);
        return result;
      }

      if (adviceOnly) return await request(choice.direction, suggestions: true);
      final direction = choice.suggestDirections
          ? await request(choice.direction, suggestions: true)
          : choice.direction;
      if (direction == null) return null;
      return await request(direction);
    } finally {
      detach();
      cancelled.dispose();
    }
  }
}

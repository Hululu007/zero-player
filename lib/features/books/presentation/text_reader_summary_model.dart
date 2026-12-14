part of 'book_reader_page.dart';

extension _TextReaderSummaryModel on _BookReaderPageState {
  bool get _summaryModelAvailable =>
      _bookModelSettingsAllowed &&
      _books.modelSharingPolicy != null &&
      _books.configuredAssistant != null;

  Future<BookSummarySectionPoint?> _openSummaryModel(
    BookSummaryVolumeGroup group,
    CancellationToken token,
    bool Function() readerAllowed,
    Listenable changes,
    BookWorkReading? work,
  ) async {
    final defaults = _books.modelBindings;
    final policy = _books.modelSharingPolicy?.call();
    final assistant = _books.configuredAssistant;
    if (defaults == null || policy == null || assistant == null) return null;
    BookModelPreflight? reviewed;
    bool allowed() =>
        readerAllowed() &&
        !token.isCancelled &&
        _summaryModelAvailable &&
        (reviewed == null || reviewed!.revision == policy.revision);
    void require() {
      token.check();
      if (!allowed()) throw const RequestCancelled();
    }

    void check(String text) {
      require();
      if (!_books.policy.textAllowed(text)) throw const ContentBlocked();
    }

    Future<BookModelAuthorization> authorize(BookSummarySynthesis scope) async {
      Future<VersionAnchor> verify() => scope.verify(
        _books,
        widget.book,
        token,
        require,
        visibleStart: (chapter, body) =>
            _chapterPresentation(chapter.title, body).sourceStart,
        work: work,
      );
      scope.checkText(check);
      final primary = await verify();
      return BookModelAuthorization.summary(
        defaults: defaults,
        policy: policy,
        store: _books.store,
        book: widget.book,
        scope: scope,
        primary: primary,
        checkScope: require,
        validateSources: verify,
      );
    }

    final scope = await group.prepare((scope) async {
      final authorization = await authorize(scope);
      final plan = await authorization.inspect(ModelScene.summary);
      if (!assistant.supports(plan, summarizeVolume: true)) {
        throw const FormatException('请先为当前总结模型核对授权，再完成分段综合');
      }
      if (reviewed != null && reviewed != plan) {
        throw const FormatException('总结模型或授权已变化，请重新核对分段');
      }
      reviewed ??= plan;
      return assistant.open(authorization, plan, check).readSavedSummary(token);
    });
    if (!mounted || !allowed()) return null;
    final authorization = await authorize(scope);
    if (!mounted || !allowed()) return null;
    bool canPrepare(BookModelPreflight plan) =>
        assistant.supports(plan, summarizeVolume: true) &&
        (reviewed == null || reviewed == plan);
    final plan = await showBookModelPreflight(
      context,
      authorization: authorization,
      chapter: '${scope.title} · ${scope.section.range}',
      selectionLength: scope.characters,
      selectionLabel: scope.isRollup ? '已核对的分段要点' : '所选分章摘要',
      changes: changes,
      allowed: allowed,
      canPrepare: canPrepare,
      initialScene: ModelScene.summary,
      fixedScene: true,
    );
    if (plan == null || !mounted || !allowed() || !canPrepare(plan)) {
      return null;
    }
    final selection = assistant.open(authorization, plan, check);
    final point = await showBookConfiguredSummary(
      context,
      selection,
      changes,
      canDispatch: _canDispatchReaderTask,
    );
    if (point == null || !mounted || !allowed()) return null;
    await selection.revalidate();
    return allowed() ? point : null;
  }
}

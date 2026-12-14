part of 'book_reader_page.dart';

extension _TextReaderAiWorkbench on _BookReaderPageState {
  bool get _aiWorkbenchAvailable =>
      widget.book.kind == BookKind.text &&
      widget.book.sourceId != 'local' &&
      _images.isEmpty &&
      (_verifiedChapterReady ||
          widget.workReading?.live != null && _workContinuityReady);

  void _scheduleInitialAiWorkbench() {
    final through = widget.continuingAiWritingThrough;
    if (!mounted ||
        !_aiWorkbenchAvailable ||
        !(widget.openAiWorkbench || through != null)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
      unawaited(
        through != null
            ? _openAiWriting(browseThrough: through)
            : _openAiWorkbench(continuing: widget.continuingAiRewrite),
      );
    });
  }

  bool Function() _captureAiAccess(CancellationToken token) {
    if (widget.workReading == null) return _captureChapterAccess(token);
    final visible = _text;
    final check = _captureWorkEdit(_chapter, visible, token);
    return () {
      try {
        if (!_aiWorkbenchAvailable) return false;
        check(visible);
        return true;
      } on Exception {
        return false;
      }
    };
  }

  Future<void> _openAiWorkbench({bool continuing = false}) async {
    final token = _token;
    if (token == null || !_aiWorkbenchAvailable) return;
    final allowed = _captureAiAccess(token);
    if (!allowed()) return;
    final reading = widget.workReading;
    final configured = _configuredTrialAvailable(reading);
    final local = _books.readingAssistant;
    _stopAutomation();
    ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar();
    final command = await Navigator.of(context, rootNavigator: true)
        .push<BookAiCommand>(
          MaterialPageRoute(
            builder: (_) => BookAiWorkbenchPage(
              chapter: _chapter.title,
              edition: reading?.label ?? '原作',
              reading: reading,
              chapterNumber: reading?.chapterNumber(_chapter) ?? _index + 1,
              wholeChapterAvailable:
                  _text.length <= BookCreativeDrafts.maxTextLength,
              hasNext: _index + 1 < _chapters.length,
              allowed: allowed,
              accessChanges: _excerptChanges,
              canGenerate:
                  configured ||
                  local?.supports(BookAssistantPurpose.creative) == true,
              canAsk: configured,
              canAskAcrossChapters: configured && _chapters.length > 1,
              openModels: _bookModelSettingsAllowed
                  ? _openBookModelSettings
                  : null,
              openPrompts: () => _openBookPromptTemplates(
                initialPurpose: BookAssistantPurpose.creative,
              ),
              canPlanWriting: configured,
              loadRewritePrompts:
                  configured || local?.supportsCustomPrompts == true
                  ? () => _rewritePromptVersions(allowed)
                  : null,
              continuing: continuing,
            ),
          ),
        );
    if (command == null || !mounted || !allowed()) return;
    switch (command.action) {
      case BookAiAction.chapterWriting:
        await openChapterWriting(
          context,
          _books,
          widget.book,
          platform: widget.platform,
          initialId: _chapter.id,
        );
      case BookAiAction.rewrite:
        final rewrite = command.rewrite!;
        if (reading == null) {
          await _openTextExcerpt(
            null,
            initialAction: _ExcerptAction.creative,
            wholeChapter: rewrite.wholeChapter,
            rewrite: rewrite,
          );
        } else {
          await _openWorkDraft(null, rewrite: rewrite);
        }
      case BookAiAction.question:
        if (reading == null) {
          await _openTextExcerpt(
            null,
            initialAction: _ExcerptAction.question,
            wholeChapter: command.wholeChapter,
          );
        } else {
          await _openWorkQuestion(reading, token, command.wholeChapter);
        }
      case BookAiAction.crossChapterQuestion:
        await _chooseReaderQuestionChapters(token, allowed);
      case BookAiAction.searchQuestion:
        await _searchReaderQuestionChapters(token, allowed);
      case BookAiAction.branches:
        await _openAiBranches(token, allowed);
      case BookAiAction.continuity:
        await _openChapterContinuity();
      case BookAiAction.writing:
        await _openAiWriting();
      case BookAiAction.repairStage:
        await _openAiWriting(affectedStage: command.stage!);
    }
  }

  Future<List<BookPromptTemplate>> _rewritePromptVersions(
    bool Function() allowed,
  ) async {
    final templates = BookPromptTemplates.forBook(_books.store, widget.book);
    final versions = await templates.availableVersions(
      BookAssistantPurpose.creative,
      () {
        if (!allowed()) throw const RequestCancelled();
      },
    );
    return [
      for (final template in versions)
        if (_books.policy.textAllowed(template.name) &&
            _books.policy.textAllowed(template.instructions))
          template,
    ];
  }

  Future<void> _openAiBranches(
    CancellationToken token,
    bool Function() allowed,
  ) async {
    try {
      await showBookWorkBranches(
        context,
        variants: BookChapterVariants(
          _books,
          widget.book,
          _chapter,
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
      if (allowed()) _readerNotice('无法读取分支列表');
    }
  }

  ReadingRange _aiWorkRange(String pinned, bool wholeChapter) {
    final shown = _chapterPresentation(_chapter.title, pinned);
    if (shown.bodyStart >= shown.text.length || shown.text != _text) {
      throw const FormatException('当前版本没有可用的正文');
    }
    if (wholeChapter) {
      return (start: shown.bodyStart, end: shown.text.length);
    }
    final progress = _progress.value;
    final offset =
        progress.offset ?? (progress.fraction * shown.text.length).round();
    return _workParagraphNear(shown.text, shown.bodyStart, offset);
  }

  Future<void> _openWorkQuestion(
    BookWorkReading reading,
    CancellationToken token,
    bool wholeChapter,
  ) async {
    final chapter = _chapter;
    final current = _captureAiAccess(token);
    try {
      final pinned = (await reading.read(chapter, token)).body;
      if (!current()) return;
      final visible = _aiWorkRange(pinned, wholeChapter);
      final shown = _chapterPresentation(chapter.title, pinned);
      final offset = shown.sourceStart - shown.bodyStart;
      final anchor = reading
          .displayChapter(chapter, pinned)
          .anchor(chapter.id, visible.start + offset, visible.end + offset);
      Future<VersionAnchor> validate([CancellationToken? request]) async {
        final checked = (await reading.read(chapter, request ?? token)).body;
        if (!current() ||
            !reading.displayChapter(chapter, checked).resolves(anchor)) {
          throw const RequestCancelled();
        }
        return anchor;
      }

      await _openModelPreflight(
        (
          chapter: chapter,
          anchor: anchor,
          start: anchor.start,
          end: anchor.end,
          visible: visible,
          token: token,
          current: current,
          validateSource: validate,
        ),
        _excerptChanges,
        initialScene: ModelScene.question,
        fixedScene: true,
      );
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (current()) _readerNotice(error.message);
    } on Exception {
      if (current()) _readerNotice('无法打开当前分支的问答');
    }
  }
}

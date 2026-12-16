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
    final localGuidance =
        local?.supports(BookAssistantPurpose.creativeDirections) == true &&
        local!.supports(BookAssistantPurpose.creative);
    final changes = _excerptChanges;
    final visible = _text;
    final bodyStart = _chapterPresentation(_chapter.title, visible).bodyStart;
    final progress = _progress.value;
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
              text: visible,
              bodyStart: bodyStart,
              position:
                  progress.offset ??
                  (progress.fraction * visible.length).round(),
              localGuidance: localGuidance,
              advise: configured || localGuidance
                  ? (dialog, rewrite, caller) => withLinkedCancellation(
                      token,
                      caller,
                      (request) =>
                          _suggestRewrite(dialog, rewrite, request, allowed),
                    )
                  : null,
              sharingChanges: configured ? _books.modelSharingPolicy!() : null,
              wholeChapterAvailable:
                  visible.length - bodyStart <=
                  BookCreativeDrafts.maxTextLength,
              hasNext: _index + 1 < _chapters.length,
              allowed: allowed,
              accessChanges: changes,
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
            rewrite.range,
            initialAction: _ExcerptAction.creative,
            // A contiguous range can cross paragraph boundaries. Keep the
            // chapter-relative anchor even when only a few lines are shared.
            wholeChapter: true,
            rewrite: rewrite,
          );
        } else {
          await _openWorkDraft(rewrite.range, rewrite: rewrite);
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

  Future<List<BookWorkTrialDirection>?> _suggestRewrite(
    BuildContext dialog,
    BookAiRewrite rewrite,
    CancellationToken token,
    bool Function() allowed,
  ) async {
    final reading = widget.workReading;
    final chapter = _chapter;
    final visible = _text;
    final book = widget.book;
    final range = rewrite.range;
    if (!allowed()) return null;
    if (reading == null) await _prepareRewriteSource(token);
    if (!mounted || !dialog.mounted || !allowed()) return null;
    final checkAccess = _captureWorkEdit(chapter, visible, token);
    void check(String text) {
      token.check();
      if (!allowed() || !_foreground) throw const RequestCancelled();
      checkAccess(text);
    }

    Future<VersionAnchor> resolve(CancellationToken request) async {
      check(visible);
      if (reading != null) {
        final pinned = (await reading.read(chapter, request)).body;
        check(pinned);
        return _workDraftAnchor(reading, chapter, pinned, visible, range);
      }
      final snapshot = await BookReadingSnapshotReader(
        _books,
      ).readLocal(book, chapter, request);
      final shown = _chapterPresentation(chapter.title, snapshot.body);
      if (shown.text != visible ||
          range.start < shown.bodyStart ||
          range.end > shown.text.length) {
        throw const FormatException('显示正文已变化，请重新打开章节');
      }
      final offset = shown.sourceStart - shown.bodyStart;
      return snapshot.chapterAnchor(range.start + offset, range.end + offset);
    }

    final anchor = await resolve(token);
    check(anchor.quote);
    if (!dialog.mounted) return null;
    final _WorkDraftSource source = (
      work: reading,
      chapter: chapter,
      anchor: anchor,
      check: check,
      verifyDisplay: ([CancellationToken? request]) async {
        final current = await resolve(request ?? token);
        if (current.displayVersion != anchor.displayVersion ||
            current.quote != anchor.quote ||
            current.start != anchor.start) {
          throw const FormatException('改写选区已变化，请重新选择');
        }
      },
      token: token,
    );
    final response = await _runScopedWorkTrial(
      dialog,
      source,
      token,
      (child) => child,
      rewrite: rewrite,
      adviceOnly: true,
    );
    if (response == null) return null;
    check(response);
    return BookWorkTrialDirection.decode(response);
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
      var anchor = _chapter;
      if (widget.workReading == null &&
          await _books.store.provenTextFingerprint(widget.book, anchor) ==
              null) {
        final proofs = await _books.store.provenTextFingerprints(widget.book);
        final available = _chapters
            .where(
              (item) =>
                  proofs.containsKey(item.id) &&
                  _books.policy.textAllowed(item.title),
            )
            .firstOrNull;
        if (available == null) {
          throw const FormatException('采用第一段改写后，就能在这里查看剧情时间线');
        }
        anchor = available;
      }
      if (!mounted || !allowed()) return;
      await showBookWorkBranches(
        context,
        variants: BookChapterVariants(
          _books,
          widget.book,
          anchor,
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

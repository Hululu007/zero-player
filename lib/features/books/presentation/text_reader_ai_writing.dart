part of 'book_reader_page.dart';

typedef _AiWritingOutcome = ({
  BookWorkBranch branch,
  BookChapter chapter,
  int through,
});

extension _TextReaderAiWriting on _BookReaderPageState {
  Future<void> _openAiWriting({
    String? affectedStage,
    int? browseThrough,
  }) async {
    final token = _token;
    final reading = widget.workReading;
    if (token == null ||
        !_aiWorkbenchAvailable ||
        !_configuredTrialAvailable(reading)) {
      return;
    }
    final allowed = _captureAiAccess(token);
    if (!allowed()) return;
    if (reading == null || !reading.canEditStory || reading.live == null) {
      _readerNotice('请选择或新建一个可编辑的全书分支，再开始多章写作');
      await _openAiBranches(token, allowed);
      return;
    }
    final chapter = _chapter;
    final text = _text;
    _stopAutomation();
    try {
      final outcome = await withLinkedCancellation(token, null, (active) {
        final validate = _captureWorkEdit(chapter, text, active);
        return _chooseAiWriting(
          reading,
          active,
          (body) {
            if (!_foreground) throw const RequestCancelled();
            validate(body);
          },
          affectedStage: affectedStage,
          browseThrough: browseThrough,
        );
      });
      if (outcome == null || !mounted || !allowed()) return;
      final offset = outcome.chapter.id == chapter.id
          ? _progress.value.offset ??
                (_progress.value.fraction * text.length).round()
          : 0;
      await _openAdoptedWorkDraft(
        outcome.chapter,
        outcome.branch,
        token,
        allowed,
        offset: offset,
        continueAiWritingThrough: affectedStage == null
            ? outcome.through
            : null,
      );
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (allowed()) _readerNotice(error.message);
    } on Exception {
      if (allowed()) _readerNotice('暂时无法打开多章写作');
    }
  }

  Future<_AiWritingOutcome?> _chooseAiWriting(
    BookWorkReading reading,
    CancellationToken token,
    void Function(String) check, {
    String? affectedStage,
    int? browseThrough,
  }) async {
    final chapter = _chapter;
    final number = reading.chapterNumber(chapter);
    final live = reading.live!;
    bool allowed() {
      try {
        check(_text);
        return _configuredTrialAvailable(reading);
      } on Exception {
        return false;
      }
    }

    final versions = BookChapterVariants(
      _books,
      widget.book,
      chapter,
      stillAllowed: allowed,
    );
    final cancelled = ValueNotifier(false);
    final detach = token.listen(() => cancelled.value = true);
    final changes = Listenable.merge([
      _excerptChanges,
      _books.modelSharingPolicy!(),
      cancelled,
    ]);
    _activeWorkTrial = token;
    try {
      final branch = await versions.editableWorkBranch(
        live.branch,
        live.revision,
        token,
      );
      if (branch == null) throw const FormatException('分支版本已变化，请重新打开后再写作');
      if (!mounted || !allowed()) return null;
      final plan = await _selectAiWritingPlan(
        reading,
        number,
        token,
        check,
        allowed,
        changes,
        affectedStage: affectedStage,
        browseThrough: browseThrough,
      );
      if (!mounted || !allowed() || plan == null) return null;
      final (:choice, :repair) = plan;
      if (choice.generateOutline) {
        return await _generateAiWritingOutline(
          reading,
          branch,
          number,
          token,
          check,
          allowed,
          changes,
        );
      }
      final updated = await _runAiWritingChoice(
        choice,
        versions,
        reading,
        branch,
        token,
        check,
        allowed,
        changes,
        repair,
      );
      return updated == null
          ? null
          : (branch: updated, chapter: chapter, through: choice.through);
    } finally {
      if (identical(_activeWorkTrial, token)) _activeWorkTrial = null;
      detach();
      cancelled.dispose();
    }
  }

  Future<({BookAiWritingChoice choice, BookWorkStageRepair? repair})?>
  _selectAiWritingPlan(
    BookWorkReading reading,
    int current,
    CancellationToken token,
    void Function(String) check,
    bool Function() allowed,
    Listenable changes, {
    String? affectedStage,
    int? browseThrough,
  }) async {
    Future<BookAiWritingChoice?> show(
      int through, {
      BookWorkStageRepair? repair,
    }) => showBookAiWritingPlans(
      context,
      reading: reading,
      currentChapter: current,
      initialThrough: through,
      lifetime: token,
      allowed: allowed,
      changes: changes,
      repair: repair,
    );

    int through = (browseThrough ?? current).clamp(1, reading.chapters.length);
    var revision = affectedStage;
    if (revision == null) {
      final choice = await show(through);
      if (choice == null || !mounted || !allowed()) return null;
      revision = choice.repairOf;
      if (revision == null) return (choice: choice, repair: null);
      through = choice.through;
    }
    final repair = await BookWorkStageRepair.prepare(
      reading,
      revision,
      through + 1,
      _books.configuredAssistant!.budget,
      check,
      token,
    );
    if (!mounted || !allowed()) return null;
    final choice = await show(through, repair: repair);
    return choice == null ? null : (choice: choice, repair: repair);
  }

  Future<BookWorkBranch?> _runAiWritingChoice(
    BookAiWritingChoice choice,
    BookChapterVariants versions,
    BookWorkReading reading,
    BookWorkBranch branch,
    CancellationToken token,
    void Function(String) check,
    bool Function() allowed,
    Listenable changes,
    BookWorkStageRepair? repair,
  ) {
    if (choice.task case final task?) {
      return _resumeAiWriting(versions, task, token, check, allowed, changes);
    }
    if (choice.outline case final outline?) {
      return _openWorkStage(
        context,
        reading,
        branch,
        outline,
        token,
        check,
        useSuggestedRange: true,
        suggestedRange: choice.next,
        browseThrough: choice.through,
        repair: repair,
      );
    }
    return _createAiWritingOutline(
      reading,
      versions,
      branch,
      reading.chapterNumber(versions.chapter),
      token,
      allowed,
      changes,
    );
  }

  Future<BookWorkBranch?> _resumeAiWriting(
    BookChapterVariants versions,
    BookWorkStageTask selected,
    CancellationToken token,
    void Function(String) check,
    bool Function() allowed,
    Listenable changes,
  ) async {
    final task = await BookWorkStageTasks(
      _books.store,
    ).read(widget.book, selected.id, () => check(widget.book.title));
    final plan = await openBookWorkStageTask(
      versions,
      task,
      limits: _books.configuredAssistant!.budget,
      check: check,
      token: token,
    );
    if (!mounted || !allowed()) return null;
    return showPreparedBookWorkStage(
      context,
      plan,
      lifetime: token,
      changes: changes,
      allowed: allowed,
      canDispatch: _canDispatchReaderTask,
      task: task,
    );
  }

  Future<BookWorkBranch?> _createAiWritingOutline(
    BookWorkReading reading,
    BookChapterVariants versions,
    BookWorkBranch branch,
    int number,
    CancellationToken token,
    bool Function() allowed,
    Listenable changes,
  ) async {
    final entry = await showBookStoryEditor(
      context,
      kind: BookStoryEntryKind.outline,
      revision: '',
      allowed: allowed,
      accessChanges: changes,
      chapterLimit: reading.chapters.length,
      outlineWindow: (
        first: number,
        last: math.min(
          reading.chapters.length,
          number + BookWorkStageScope.maxChapters - 1,
        ),
      ),
    );
    if (entry == null || !mounted || !allowed()) return null;
    return versions.saveWorkStoryEntry(
      expected: branch,
      chapterId: versions.chapter.id,
      entry: entry,
      entryDigest: null,
      token: token,
    );
  }
}

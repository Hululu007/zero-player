part of 'book_reader_page.dart';

extension _TextReaderWorkStage on _BookReaderPageState {
  GenerateWorkStoryStage? _workStageGenerator(
    BookWorkReading reading,
    void Function(String) check,
  ) => !reading.canEditStory || !_configuredTrialAvailable(reading)
      ? null
      : (dialog, branch, outline, token) =>
            _openWorkStage(dialog, reading, branch, outline, token, check);

  Future<BookWorkBranch?> _openWorkStage(
    BuildContext dialog,
    BookWorkReading reading,
    BookWorkBranch branch,
    BookWorkStoryNote outline,
    CancellationToken token,
    void Function(String) readerCheck, {
    bool useSuggestedRange = false,
    BookWorkStageRange? suggestedRange,
    int? browseThrough,
    BookWorkStageRepair? repair,
  }) async {
    final assistant = _books.configuredAssistant!;
    final policy = _books.modelSharingPolicy!();
    void check(String text) {
      token.check();
      if (!_foreground) throw const RequestCancelled();
      readerCheck(text);
    }

    bool allowed() {
      try {
        check(outline.entry.searchable);
        return true;
      } on Exception {
        return false;
      }
    }

    final cancelled = ValueNotifier(false);
    final detach = token.listen(() => cancelled.value = true);
    final changes = Listenable.merge([_excerptChanges, policy, cancelled]);
    _activeWorkTrial = token;
    try {
      final setup = await chooseBookWorkStageScope(
        dialog,
        outline: outline.entry,
        catalog: reading.chapters,
        limit: assistant.budget,
        allowed: allowed,
        changes: changes,
        initial: repair?.seed.range ?? suggestedRange,
        repair: repair,
        reading: useSuggestedRange ? reading : null,
        loadPrompts: useSuggestedRange
            ? () => _rewritePromptVersions(allowed)
            : null,
      );
      if (setup == null || !dialog.mounted || !allowed()) return null;
      final plan = await BookWorkStagePlan.prepare(
        reading: reading,
        branch: branch,
        outline: outline,
        scope: setup.scope,
        limits: assistant.budget,
        checkScope: check,
        token: token,
        templateOverride: setup.prompt,
      );
      if (!dialog.mounted || !allowed()) return null;
      return await showPreparedBookWorkStage(
        dialog,
        plan,
        lifetime: token,
        changes: changes,
        allowed: allowed,
        canDispatch: _canDispatchReaderTask,
        browseThrough: browseThrough,
      );
    } finally {
      if (identical(_activeWorkTrial, token)) _activeWorkTrial = null;
      detach();
      cancelled.dispose();
    }
  }
}

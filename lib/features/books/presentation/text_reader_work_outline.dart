part of 'book_reader_page.dart';

extension _TextReaderWorkOutline on _BookReaderPageState {
  Future<_AiWritingOutcome?> _generateAiWritingOutline(
    BookWorkReading reading,
    BookWorkBranch branch,
    int current,
    CancellationToken token,
    void Function(String) check,
    bool Function() allowed,
    Listenable changes,
  ) async {
    final scope = await chooseBookWorkOutlineScope(
      context,
      reading: reading,
      currentChapter: current,
      allowed: allowed,
      changes: changes,
    );
    if (scope == null || !mounted || !allowed()) return null;
    final plan = await BookWorkOutlinePlan.prepare(
      reading: reading,
      branch: branch,
      scope: scope,
      check: check,
      token: token,
    );
    if (!mounted || !allowed()) return null;
    final assistant = _books.configuredAssistant!;
    final authorization = plan.authorization();
    final binding = await showBookModelPreflight(
      context,
      authorization: authorization,
      chapter: '阶段提纲 · 第 ${scope.first}–${scope.last} 章',
      selectionLength: plan.excerptLength,
      selectionLabel: '所选章节的阅读片段',
      changes: changes,
      allowed: allowed,
      initialScene: ModelScene.rewrite,
      fixedScene: true,
      canPrepare: (candidate) =>
          assistant.supports(candidate, storyContext: plan.facts),
    );
    if (binding == null || !mounted || !allowed()) return null;
    final selection = assistant.open(
      authorization,
      binding,
      plan.check,
      storyContext: plan.facts,
      outlineRecipe: plan.recipe,
    );
    final reply = await showBookConfiguredFixedRequest(
      context,
      selection,
      changes,
      input: scope.direction,
      canDispatch: _canDispatchReaderTask,
    );
    if (reply == null || !mounted || !allowed()) return null;
    final draft = plan.suggestion(reply);
    return _editGeneratedOutline(plan, draft, selection, token, changes);
  }

  Future<_AiWritingOutcome?> _editGeneratedOutline(
    BookWorkOutlinePlan plan,
    BookStoryEntry draft,
    BookConfiguredSelection selection,
    CancellationToken token,
    Listenable changes,
  ) async {
    final invalidated = ValueNotifier(false);
    var editing = true;
    bool allowed() {
      if (invalidated.value) return false;
      try {
        selection.check();
        return true;
      } on Exception {
        return false;
      }
    }

    final updates = _books.store.db.changesFor(const {'app_meta'}).listen((_) {
      if (!allowed()) return;
      unawaited(
        selection.revalidate().then<void>(
          (_) {},
          onError: (Object _) {
            if (editing) invalidated.value = true;
          },
        ),
      );
    });
    try {
      await selection.revalidate();
      if (!mounted || !allowed()) return null;
      final entry = await showBookStoryEditor(
        context,
        kind: BookStoryEntryKind.outline,
        revision: plan.anchor.displayVersion,
        allowed: allowed,
        accessChanges: Listenable.merge([changes, invalidated]),
        existing: draft,
        chapterLimit: plan.reading.chapters.length,
        outlineWindow: draft.activeChapters,
        fixedOutlineWindow: true,
      );
      if (entry == null || !mounted || !allowed()) return null;
      plan.check(entry.searchable);
      final chapter = plan.firstChapter;
      final versions = BookChapterVariants(
        _books,
        widget.book,
        chapter,
        stillAllowed: allowed,
      );
      final branch = await versions.saveWorkStoryEntry(
        expected: plan.branch,
        chapterId: chapter.id,
        entry: entry,
        entryDigest: null,
        token: token,
        evidence: plan.anchor,
        validateSource: selection.revalidate,
      );
      return (
        branch: branch,
        chapter: chapter,
        through: entry.activeChapters!.last!,
      );
    } finally {
      editing = false;
      await updates.cancel();
      invalidated.dispose();
    }
  }
}

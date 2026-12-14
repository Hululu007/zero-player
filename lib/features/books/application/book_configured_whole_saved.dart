part of 'book_configured_chapter_translation.dart';

typedef _VerifiedWholeTask = ({
  Map<String, String> fingerprints,
  List<String> versions,
  BookWholeTranslationContexts contexts,
  ConfiguredTranslationRecipe recipe,
});

extension _SavedWholeChapterReader on BookConfiguredWholeTranslation {
  Future<T> _withSavedTask<T>(
    BookModelPreflight plan,
    BookTranslationTask task,
    CancellationToken caller,
    Future<T> Function(
      _VerifiedWholeTask saved,
      CancellationToken token,
      void Function() require,
    )
    read, {
    bool atomic = false,
  }) => _base._work(caller, (token) {
    Future<T> run() => _readTask(plan, task, token, read);
    return atomic ? _books.store.db.transaction(run) : run();
  });

  Future<T> _readTask<T>(
    BookModelPreflight plan,
    BookTranslationTask task,
    CancellationToken token,
    Future<T> Function(
      _VerifiedWholeTask saved,
      CancellationToken token,
      void Function() require,
    )
    read,
  ) async {
    _checkPrevious(
      plan,
      _base._languages(plan, task.language, task.sourceLanguage),
      task,
    );
    if (task.completedChapters == 0) {
      throw const FormatException('当前语言还没有已完成章节');
    }
    void require() {
      token.check();
      _base.check(plan);
    }

    await _base._validate(plan, token);
    final fingerprints = await _inventory(require);
    final contexts = BookWholeTranslationContexts(task.dependencies, chapters);
    final versions = <String>[];
    for (final (position, chapter) in chapters.indexed) {
      require();
      final snapshot = await _snapshot(chapter, fingerprints, token);
      contexts.capture(position, snapshot, _base._checkText);
      versions.add(snapshot.chapter.displayVersion);
    }
    _checkVersion(task, _version(fingerprints, versions, contexts));
    final recipe = await _base._loadRecipe(plan, task, require);
    _lastInventory = fingerprints;
    final result = await read(
      (
        fingerprints: fingerprints,
        versions: versions,
        contexts: contexts,
        recipe: recipe,
      ),
      token,
      require,
    );
    await _checkInventory(fingerprints, require);
    await _base._validate(plan, token);
    require();
    return result;
  }

  // One chapter transaction keeps its original, referenced summaries and
  // cached translations consistent while allowing other work between chapters.
  Future<({BookReadingSnapshot snapshot, List<BookTranslationBlock> blocks})>
  _readSavedChapter(
    BookModelPreflight plan,
    BookTranslationTask task,
    _VerifiedWholeTask saved,
    int index,
    CancellationToken token,
    void Function() require, {
    int? blockIndex,
  }) => _books.store.db.transaction(() async {
    if (index < 0 ||
        index >= task.completedChapters ||
        index >= chapters.length) {
      throw const FormatException('此章节尚未完成翻译');
    }
    require();
    final chapter = chapters[index];
    final source = await _snapshot(chapter, saved.fingerprints, token);
    if (source.chapter.displayVersion != saved.versions[index]) {
      throw const FormatException('本章显示版本已变化，请重新核对整书任务');
    }
    final context = saved.contexts.forChapter(index);
    await _checkSummarySources(saved.fingerprints, context, token, require);
    final scope = _chapterScope(
      chapter,
      source,
      saved.fingerprints,
      plan,
      context,
    );
    if (blockIndex != null &&
        (blockIndex < 0 || blockIndex >= scope.blocks.length)) {
      throw const FormatException('所选段落已变化，请重新复核');
    }
    final blocks = <BookTranslationBlock>[];
    final selected = blockIndex == null
        ? scope.blocks.indexed
        : [(blockIndex, scope.blocks[blockIndex])];
    for (final (position, anchor) in selected) {
      require();
      final selection = scope._select(
        plan,
        saved.recipe,
        anchor,
        () async => source,
      );
      final translated = await selection.readSavedTranslation(
        task.language,
        token,
        sourceLanguage: task.sourceLanguage,
      );
      blocks.add((
        original: anchor,
        translated: translated,
        index: position,
        total: scope.blocks.length,
      ));
    }
    require();
    return (snapshot: source, blocks: blocks);
  });
}

part of 'book_configured_chapter_translation.dart';

final class MissingWholeTranslationChapters implements Exception {
  MissingWholeTranslationChapters(Iterable<BookChapter> chapters)
    : chapters = List.unmodifiable(chapters);

  final List<BookChapter> chapters;
}

final class SavedTranslatedChapter {
  SavedTranslatedChapter._(
    this._task,
    this.progress,
    Iterable<BookTranslationBlock> blocks,
  ) : blocks = List.unmodifiable(blocks);

  final BookTranslationTask _task;
  final BookTranslationProgress progress;
  final List<BookTranslationBlock> blocks;
}

typedef _ReviewedWholeChapter = ({
  String displayVersion,
  int approvedBlocks,
  ConfiguredChapterDraft? draft,
});

final class ConfiguredWholeDraft implements ConfiguredTranslationDraft {
  ConfiguredWholeDraft._(
    this._scope,
    this._recipe,
    this._displayVersion,
    this._contexts, {
    required this.plan,
    required this.language,
    required this.sourceLanguage,
    required Map<String, String> fingerprints,
    required List<_ReviewedWholeChapter> reviewed,
    required this.usage,
    required this.remaining,
    required this.total,
    required this.approvedBlocks,
  }) : _fingerprints = Map.unmodifiable(fingerprints),
       _reviewed = List.unmodifiable(reviewed);

  final BookConfiguredWholeTranslation _scope;
  final ConfiguredTranslationRecipe _recipe;
  final String _displayVersion;
  final BookWholeTranslationContexts _contexts;
  BookTranslationDependencies get dependencies => _contexts.dependencies;
  final Map<String, String> _fingerprints;
  final List<_ReviewedWholeChapter> _reviewed;
  int _firstChapter = 0;
  bool _started = false;

  @override
  final BookModelPreflight plan;
  @override
  final String language;
  @override
  final String? sourceLanguage;
  @override
  final BookAssistantUsage usage;
  @override
  final BookTranslationEstimate remaining;
  @override
  final int total, approvedBlocks;
  @override
  int get chapterCount => _scope.chapters.length;
  @override
  bool get complete => approvedBlocks == total;
  @override
  bool get canRun =>
      approvedBlocks > 0 &&
      (requestsForReview.isEmpty ||
          _scope._base.assistant.canExecuteWith(
            plan.binding!.service!.protocol,
          ));
  @override
  Iterable<ConfiguredTranslationRequest> get requestsForReview => _reviewed
      .expand((chapter) => chapter.draft?.requestsForReview ?? const []);
}

/// Keeps a single reviewed budget across the frozen local chapter catalog.
/// Unsent payloads are limited by the daily budget; cached chapters are reread
/// one at a time from their persisted result records.
final class BookConfiguredWholeTranslation {
  BookConfiguredWholeTranslation(this._base, Iterable<BookChapter> chapters)
    : chapters = List.unmodifiable(chapters);

  final BookConfiguredChapterTranslation _base;
  final List<BookChapter> chapters;
  BooksRepository get _books => _base.books;
  Book get _book => _base.book;
  Map<String, String>? _lastInventory;

  static Future<void> inspectCatalog(
    BooksRepository books,
    Book book,
    List<BookChapter> chapters,
    CancellationToken caller,
    bool Function() allowed,
  ) => books.runChapterModelWork(
    caller,
    (token) => _readInventory(books, book, chapters, () {
      token.check();
      if (!allowed() || books.store.vault.isPrivate(book.id)) {
        throw const RequestCancelled();
      }
    }),
  );

  Future<void> validate(BookModelPreflight plan) =>
      _base._work(_base.reader, (token) async {
        await _base._validate(plan, token);
        if (_lastInventory case final expected?) {
          await _checkInventory(expected, () {
            token.check();
            _base.check(plan);
          });
        }
      });

  Future<List<BookTranslationTask>> completedTasks(
    BookModelPreflight plan,
    String language,
    CancellationToken caller, {
    String? taskId,
    String? sourceLanguage,
  }) => _base._work(caller, (token) async {
    final languages = _base._languages(plan, language, sourceLanguage);
    void require() {
      token.check();
      _base.check(plan);
    }

    require();
    final provider = configuredTranslationProvider(plan.binding)!;
    final records = await BookTranslationTasks(
      _books.store,
    ).list(_book, require);
    return [
      for (final entry in records)
        if (entry.configured &&
            entry.whole &&
            entry.providerId == provider.id &&
            entry.language == languages.target &&
            entry.sourceLanguage == languages.source &&
            entry.chapterCount == chapters.length &&
            entry.completedChapters > 0 &&
            (taskId == null || entry.id == taskId))
          entry,
    ];
  });

  Future<ConfiguredWholeDraft> preview(
    BookModelPreflight plan,
    String language,
    CancellationToken caller, {
    BookTranslationTask? previous,
    BookTranslationDependencies? dependencies,
    String? sourceLanguage,
  }) => _base._work(caller, (token) async {
    final languages = _base._languages(plan, language, sourceLanguage);
    _checkPrevious(plan, languages, previous);
    if (previous != null &&
        dependencies != null &&
        dependencies.identity != previous.dependencies.identity) {
      throw const FormatException('继续任务须使用原来的前章摘要关联');
    }
    final chosen =
        previous?.dependencies ??
        dependencies ??
        BookTranslationDependencies.empty;
    if (plan.scene == ModelScene.onlineTranslation && !chosen.isEmpty) {
      throw const FormatException('前章摘要适用于 AI 翻译');
    }
    final contexts = BookWholeTranslationContexts(chosen, chapters);
    void require() {
      token.check();
      _base.check(plan);
      _base._checkText(languages.target);
    }

    await _base._validate(plan, token);
    final usage = await _base._accounting(plan).usage();
    final recipe = await _base._loadRecipe(plan, previous, require);
    final fingerprints = await _inventory(require);
    final draft = await _buildDraft(
      plan,
      languages,
      recipe,
      usage,
      fingerprints,
      contexts,
      token,
      require,
    );
    _checkVersion(previous, draft._displayVersion);
    if (previous != null) {
      // Completed chapters have been checked against the frozen recipe. Keep
      // one chapter available for display even when every result was saved.
      final limit = previous.completedChapters.clamp(0, draft._reviewed.length);
      while (draft._firstChapter < limit &&
          draft._firstChapter + 1 < draft._reviewed.length &&
          draft._reviewed[draft._firstChapter].draft == null) {
        draft._firstChapter++;
      }
    }
    _lastInventory = fingerprints;
    return draft;
  });

  Future<ConfiguredWholeDraft> _buildDraft(
    BookModelPreflight plan,
    BookTranslationLanguages languages,
    ConfiguredTranslationRecipe recipe,
    BookAssistantUsage usage,
    Map<String, String> fingerprints,
    BookWholeTranslationContexts contexts,
    CancellationToken token,
    void Function() require,
  ) async {
    final reviewed = <_ReviewedWholeChapter>[];
    final versions = <String>[];
    var total = 0, approved = 0, requests = 0, characters = 0;
    var windowRequests = 0, windowCharacters = 0;
    var prefixOpen = true;
    for (final (index, chapter) in chapters.indexed) {
      require();
      final source = await _snapshot(chapter, fingerprints, token);
      contexts.capture(index, source, _base._checkText);
      final scope = _chapterScope(
        chapter,
        source,
        fingerprints,
        plan,
        contexts.forChapter(index),
      );
      final draft = await _books.store.db.transaction(
        () => scope._previewFromSnapshot(
          plan,
          languages,
          recipe,
          (
            requests: prefixOpen
                ? usage.requests + windowRequests
                : usage.budget.requests,
            characters: usage.characters + windowCharacters,
            budget: usage.budget,
          ),
          source,
          token,
          require,
        ),
      );
      versions.add(scope.displayVersion);
      total += draft.total;
      requests += draft.remaining.requests;
      characters += draft.remaining.characters;
      if (!prefixOpen) continue;
      if (draft.approvedBlocks > 0) {
        approved += draft.approvedBlocks;
        final sends = draft.newRequests;
        windowRequests += sends.length;
        windowCharacters += sends.fold(
          0,
          (sum, item) => sum + item.$2.request.characters,
        );
        reviewed.add((
          displayVersion: scope.displayVersion,
          approvedBlocks: draft.approvedBlocks,
          draft: sends.isEmpty ? null : draft,
        ));
      }
      prefixOpen = draft.complete;
    }
    await _checkInventory(fingerprints, require);
    return ConfiguredWholeDraft._(
      this,
      recipe,
      _version(fingerprints, versions, contexts),
      contexts,
      plan: plan,
      language: languages.target,
      sourceLanguage: languages.source,
      fingerprints: fingerprints,
      reviewed: reviewed,
      usage: usage,
      remaining: (requests: requests, characters: characters),
      total: total,
      approvedBlocks: approved,
    );
  }

  Future<bool> run(
    ConfiguredWholeDraft draft,
    CancellationToken caller, {
    required Future<bool> Function() canDispatch,
    required void Function(BookTranslationProgress) report,
    required void Function(BookTranslationTask) started,
  }) => _base._work(caller, (token) async {
    if (!identical(draft._scope, this) || !draft.canRun || draft._started) {
      throw const FormatException('请重新核对整书请求及剩余额度');
    }
    void require() {
      token.check();
      _base.check(draft.plan);
    }

    await _base._validate(draft.plan, token);
    await _checkInventory(draft._fingerprints, require);
    final key = (_books.store, _book.id, draft.language);
    if (!BookConfiguredChapterTranslation._active.add(key)) {
      throw const FormatException('本书已有同语言翻译在运行');
    }
    draft._started = true;
    try {
      await BookTranslationTasks(_books.store).track(
        book: _book,
        chapters: chapters,
        whole: true,
        provider: configuredTranslationProvider(draft.plan.binding)!.id,
        language: draft.language,
        sourceLanguage: draft.sourceLanguage,
        check: require,
        report: report,
        started: started,
        glossaryRevision: draft._recipe.glossary.revision,
        promptRevision: draft._recipe.template?.id,
        displayVersion: draft._displayVersion,
        dependencies: draft.dependencies,
        allowIncomplete: true,
        work: scheduleOrderedTranslation(
          concurrency: _books.parallelism[BookPool.translation],
          chapters: chapters,
          approvedChapters: draft._reviewed.length,
          firstChapter: draft._firstChapter,
          owner: token,
          check: require,
          validatePlan: (_) => _checkInventory(draft._fingerprints, require),
          canOverlap: draft._contexts.canOverlap,
          open: (index, active) =>
              _openReviewed(draft, index, active, canDispatch),
        ),
      );
      return draft.complete;
    } finally {
      BookConfiguredChapterTranslation._active.remove(key);
    }
  });

  Stream<BookTranslationBlock> _openReviewed(
    ConfiguredWholeDraft draft,
    int index,
    CancellationToken token,
    Future<bool> Function() canDispatch,
  ) async* {
    final reviewed = draft._reviewed[index];
    if (reviewed.draft case final existing?) {
      yield* existing._scope._blocksFor(existing, token, canDispatch);
      return;
    }
    final chapter = chapters[index];
    final source = await _snapshot(chapter, draft._fingerprints, token);
    if (source.chapter.displayVersion != reviewed.displayVersion) {
      throw const FormatException('离线章文的显示版本已变化');
    }
    final scope = _chapterScope(
      chapter,
      source,
      draft._fingerprints,
      draft.plan,
      draft._contexts.forChapter(index),
    );
    final saved = _cachedDraft(
      scope,
      draft.plan,
      draft.language,
      draft.sourceLanguage,
      draft._recipe,
      draft.usage,
      reviewed.approvedBlocks,
    );
    yield* scope._blocksFor(saved, token, canDispatch);
  }

  Future<SavedTranslatedChapter> readChapter(
    BookModelPreflight plan,
    BookTranslationTask task,
    int index,
    CancellationToken caller,
  ) => _withSavedTask(plan, task, caller, (saved, token, require) async {
    final (:blocks, snapshot: _) = await _readSavedChapter(
      plan,
      task,
      saved,
      index,
      token,
      require,
    );
    return SavedTranslatedChapter._(task, (
      chapter: chapters[index],
      chapterIndex: index,
      chapterCount: chapters.length,
      block: blocks.last,
    ), blocks);
  });

  Future<BookReadingSnapshot> adoptChapter(
    BookModelPreflight plan,
    SavedTranslatedChapter viewed,
    CancellationToken caller,
  ) => _withSavedTask(plan, viewed._task, caller, (
    saved,
    token,
    require,
  ) async {
    final task = viewed._task;
    final index = viewed.progress.chapterIndex;
    final records = await BookTranslationTasks(
      _books.store,
    ).list(_book, require);
    final current = records.where((entry) => entry.id == task.id).firstOrNull;
    if (current == null ||
        current.completedChapters <= index ||
        current.displayVersion != task.displayVersion ||
        current.sourceLanguage != task.sourceLanguage ||
        current.glossaryRevision != task.glossaryRevision ||
        current.promptRevision != task.promptRevision ||
        current.dependencies.identity != task.dependencies.identity) {
      throw const FormatException('任务的已完成章节已变化，请重新打开译文');
    }
    final (:blocks, :snapshot) = await _readSavedChapter(
      plan,
      task,
      saved,
      index,
      token,
      require,
    );
    if (blocks.length != viewed.blocks.length ||
        blocks.indexed.any(
          (item) => item.$2.translated != viewed.blocks[item.$1].translated,
        )) {
      throw const FormatException('已保存译文已变化，请重新打开后采用');
    }
    await BookAdoptedTranslations(_books).adopt(
      book: _book,
      chapter: chapters[index],
      snapshot: snapshot,
      language: task.language,
      translated: viewed.blocks,
      check: () {
        caller.check();
        _base.reader.check();
        require();
      },
      keepProofreading: true,
      settings: task.settings,
    );
    return snapshot;
  }, atomic: true);

  Future<BookTerminologyReview> reviewTerminology(
    BookModelPreflight plan,
    BookTranslationTask task,
    CancellationToken caller,
  ) => _withSavedTask(plan, task, caller, (saved, token, require) async {
    final scanner = BookTerminologyScanner(
      saved.recipe.glossary,
      task.language,
    );
    for (var index = 0; index < task.completedChapters; index++) {
      final (:blocks, snapshot: _) = await _readSavedChapter(
        plan,
        task,
        saved,
        index,
        token,
        require,
      );
      for (final block in blocks) {
        require();
        scanner.inspect(index, block);
      }
    }
    return scanner.finish(task.completedChapters, chapters.length);
  });

  Future<BookTranslationBlock> readTerminologyFinding(
    BookModelPreflight plan,
    BookTranslationTask task,
    BookTerminologyFinding finding,
    CancellationToken caller,
  ) => _withSavedTask(plan, task, caller, (saved, token, require) async {
    final (:blocks, snapshot: _) = await _readSavedChapter(
      plan,
      task,
      saved,
      finding.chapterIndex,
      token,
      require,
      blockIndex: finding.blockIndex,
    );
    final block = blocks.single;
    if (versionTextDigest(block.translated) != finding.translationDigest) {
      throw const FormatException('该段译文已变化，请重新复核术语');
    }
    return block;
  });

  ConfiguredChapterDraft _cachedDraft(
    BookConfiguredChapterTranslation scope,
    BookModelPreflight plan,
    String language,
    String? sourceLanguage,
    ConfiguredTranslationRecipe recipe,
    BookAssistantUsage usage,
    int approved,
  ) => ConfiguredChapterDraft._(
    scope,
    plan,
    language,
    sourceLanguage,
    recipe,
    usage,
    (requests: 0, characters: 0),
    approved,
    const {},
  );

  BookConfiguredChapterTranslation _chapterScope(
    BookChapter chapter,
    BookReadingSnapshot source,
    Map<String, String> fingerprints,
    BookModelPreflight plan,
    BookTranslationContext? context,
  ) => BookConfiguredChapterTranslation(
    books: _books,
    book: _book,
    chapter: chapter,
    source: source,
    reader: _base.reader,
    allowed: _base.allowed,
    defaults: _base.defaults,
    policy: _base.policy,
    assistant: _base.assistant,
    chapterContext: context,
    validateWhole: (token) =>
        _validateChapterScope(plan, fingerprints, context, token),
  );

  Future<void> _validateChapterScope(
    BookModelPreflight plan,
    Map<String, String> fingerprints,
    BookTranslationContext? context,
    CancellationToken token,
  ) async {
    void require() {
      token.check();
      _base.check(plan);
    }

    await _checkInventory(fingerprints, require);
    await _checkSummarySources(fingerprints, context, token, require);
  }

  Future<void> _checkSummarySources(
    Map<String, String> fingerprints,
    BookTranslationContext? context,
    CancellationToken token,
    void Function() require,
  ) async {
    for (final summary
        in context?.summaries ?? const <BookTranslationSummary>[]) {
      require();
      final snapshot = await _snapshot(summary.chapter, fingerprints, token);
      require();
      if (snapshot.chapter.displayVersion != summary.displayVersion) {
        throw const FormatException('前章摘要的原文已变化，请重新准备整书翻译');
      }
      _base._checkText(summary.text);
    }
  }

  Future<BookReadingSnapshot> _snapshot(
    BookChapter chapter,
    Map<String, String> fingerprints,
    CancellationToken token,
  ) async {
    final snapshot = await BookReadingSnapshotReader(
      _books,
    ).read(_book, chapter, token);
    if (snapshot.proofFingerprint != fingerprints[chapter.id]) {
      throw const FormatException('离线章文已变化，请重新准备整书翻译');
    }
    return snapshot;
  }

  Future<Map<String, String>> _inventory(void Function() require) =>
      _readInventory(_books, _book, chapters, require);

  static Future<Map<String, String>> _readInventory(
    BooksRepository books,
    Book book,
    List<BookChapter> chapters,
    void Function() require,
  ) => books.store.db.transaction(() async {
    await requireWholeTranslationCatalog(
      books,
      book,
      chapters,
      require,
      exactTitles: true,
    );
    final saved = await books.store.provenTextFingerprints(book);
    final selected = <String, String>{};
    final missing = <BookChapter>[];
    for (final chapter in chapters) {
      require();
      books.requireBook(book, chapter);
      if (saved[chapter.id] case final fingerprint?) {
        selected[chapter.id] = fingerprint;
      } else {
        missing.add(chapter);
      }
    }
    if (missing.isNotEmpty) throw MissingWholeTranslationChapters(missing);
    return selected;
  });

  Future<void> _checkInventory(
    Map<String, String> expected,
    void Function() require,
  ) async {
    final current = await _inventory(require);
    if (current.length != expected.length ||
        current.entries.any((entry) => expected[entry.key] != entry.value)) {
      throw const FormatException('离线目录或章文已变化，请重新准备翻译');
    }
    require();
  }

  void _checkPrevious(
    BookModelPreflight plan,
    BookTranslationLanguages languages,
    BookTranslationTask? previous,
  ) {
    if (previous != null &&
        (!previous.configured ||
            !previous.whole ||
            previous.providerId !=
                configuredTranslationProvider(plan.binding)?.id ||
            previous.language != languages.target ||
            previous.sourceLanguage != languages.source ||
            plan.scene == ModelScene.onlineTranslation &&
                !previous.dependencies.isEmpty ||
            previous.chapterCount != chapters.length)) {
      throw const FormatException('任务的原目录或翻译配置已变化');
    }
  }

  void _checkVersion(BookTranslationTask? previous, String digest) {
    if (previous != null && previous.displayVersion != digest) {
      throw const FormatException('任务的原目录或正文显示版本已变化');
    }
  }

  String _version(
    Map<String, String> fingerprints,
    List<String> versions,
    BookWholeTranslationContexts contexts,
  ) => versionTextDigest(
    jsonEncode([
      for (final (i, chapter) in chapters.indexed)
        [chapter.id, chapter.title, fingerprints[chapter.id], versions[i]],
      if (contexts.identity case final context?)
        ['chapterDependencies', context],
    ]),
  );
}

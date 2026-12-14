import 'dart:convert';

import '../../../core/network/cancellation_token.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../settings/domain/book_parallelism.dart';
import '../../supervision/application/external_sharing_policy.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/book_assistant_usage_store.dart';
import '../data/book_store.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_text_version.dart';
import '../domain/book_translation_dependencies.dart';
import 'book_adopted_translations.dart';
import 'book_chapter_translation.dart';
import 'book_model_authorization.dart';
import 'book_prompt_templates.dart';
import 'book_reading_assistant.dart';
import 'book_reading_snapshot.dart';
import 'book_text_model_request.dart';
import 'book_translation_context.dart';
import 'book_translation_glossary.dart';
import 'book_translation_settings.dart';
import 'book_translation_tasks.dart';
import 'book_translation_terminology_review.dart';
import 'book_whole_translation.dart';

part 'book_configured_whole_translation.dart';
part 'book_configured_whole_saved.dart';

typedef ConfiguredTranslationRequest = ({
  BookChapter chapter,
  int block,
  BookConfiguredRequestPreview draft,
});
typedef _ReviewedChapterBlock = ({
  BookConfiguredSelection selection,
  BookConfiguredRequestPreview draft,
});

sealed class ConfiguredTranslationDraft {
  BookModelPreflight get plan;
  String get language;
  String? get sourceLanguage;
  BookAssistantUsage get usage;
  BookTranslationEstimate get remaining;
  int get total;
  int get chapterCount;
  int get approvedBlocks;
  bool get complete;
  bool get canRun;
  Iterable<ConfiguredTranslationRequest> get requestsForReview;
}

final class ConfiguredChapterDraft implements ConfiguredTranslationDraft {
  ConfiguredChapterDraft._(
    this._scope,
    this.plan,
    this.language,
    this.sourceLanguage,
    this._recipe,
    this.usage,
    this.remaining,
    this._end,
    Map<int, _ReviewedChapterBlock> requests,
  ) : _requests = Map.unmodifiable(requests);

  final BookConfiguredChapterTranslation _scope;
  @override
  final BookModelPreflight plan;
  @override
  final String language;
  @override
  final String? sourceLanguage;
  final ConfiguredTranslationRecipe _recipe;
  @override
  final BookAssistantUsage usage;
  @override
  final BookTranslationEstimate remaining;
  final int _end;
  final Map<int, _ReviewedChapterBlock> _requests;
  bool _started = false;

  @override
  int get total => _scope.blocks.length;
  @override
  int get chapterCount => 1;
  @override
  bool get complete => _end == total;
  @override
  int get approvedBlocks => _end;
  @override
  bool get canRun =>
      _end > 0 &&
      (_requests.isEmpty ||
          _scope.assistant.canExecuteWith(plan.binding!.service!.protocol));
  Iterable<(int, BookConfiguredRequestPreview)> get newRequests =>
      _requests.entries.map((entry) => (entry.key, entry.value.draft));

  @override
  Iterable<ConfiguredTranslationRequest> get requestsForReview =>
      _requests.entries.map(
        (entry) => (
          chapter: _scope.chapter,
          block: entry.key,
          draft: entry.value.draft,
        ),
      );
}

/// Plans one verified chapter and permits only the reviewed requests to run.
/// A later budget window reconstructs finished blocks from durable replies.
final class BookConfiguredChapterTranslation {
  BookConfiguredChapterTranslation({
    required this.books,
    required this.book,
    required this.chapter,
    required BookReadingSnapshot source,
    required this.reader,
    required this.allowed,
    required this.defaults,
    required this.policy,
    required this.assistant,
    this.validateWhole,
    this.chapterContext,
  }) : displayVersion = source.chapter.displayVersion,
       blocks = List.unmodifiable(
         source.chapter.blocks(BookReadingAssistant.chapterBlockLength),
       ) {
    if (blocks.isEmpty) throw const FormatException('本章没有可翻译的正文');
  }

  final BooksRepository books;
  final Book book;
  final BookChapter chapter;
  final CancellationToken reader;
  final bool Function() allowed;
  final ModelSceneBindings defaults;
  final ExternalSharingPolicy policy;
  final BookConfiguredAssistant assistant;
  final String displayVersion;
  final List<VersionAnchor> blocks;
  final Future<void> Function(CancellationToken)? validateWhole;
  final BookTranslationContext? chapterContext;
  late final authorization = _authorization(blocks.first);
  static final _active = <(BookStore, String, String)>{};

  static bool available(BooksRepository books) =>
      books.configuredAssistant != null &&
      books.modelBindings != null &&
      books.modelSharingPolicy != null;

  static Future<ConfiguredChapterProvider?> resolveProvider(
    BooksRepository books,
    Book book,
    void Function() check, {
    String? providerId,
  }) async {
    final providers = await resolveProviders(books, book, check);
    return providerId == null
        ? providers.values.firstOrNull
        : providers[translationSceneForProvider(providerId)];
  }

  static Future<Map<ModelScene, ConfiguredChapterProvider>> resolveProviders(
    BooksRepository books,
    Book book,
    void Function() check,
  ) async {
    if (!available(books) ||
        book.kind != BookKind.text ||
        book.sourceId == 'local') {
      return const {};
    }
    return books.runChapterModelWork(CancellationToken(), (token) async {
      void require() {
        token.check();
        check();
      }

      await books.store.vault.ensureLoaded();
      require();
      if (books.store.vault.isPrivate(book.id)) return {};
      final bindings = books.modelBindings!.forBook(books.store, book);
      return {
        for (final scene in configuredTranslationScenes)
          scene: ?configuredTranslationProvider(
            await bindings.resolve(scene, require),
          ),
      };
    });
  }

  void check(BookModelPreflight plan) {
    if (!configuredTranslationScenes.contains(plan.scene) ||
        !assistant.supports(plan) ||
        configuredTranslationProvider(plan.binding) == null) {
      throw const FormatException('所选配置暂不支持本章翻译');
    }
    authorization.checkAllowed(plan);
  }

  Future<void> validate(BookModelPreflight plan) =>
      _work(reader, (token) => _validate(plan, token));

  Future<void> _validate(
    BookModelPreflight plan,
    CancellationToken token,
  ) async {
    token.check();
    check(plan);
    await authorization.validateAllowed(plan);
    token.check();
  }

  Future<BookAssistantUsage> usage(BookModelPreflight plan) =>
      _work(reader, (token) async {
        await _validate(plan, token);
        return _accounting(plan).usage();
      });

  Future<void> setLimits(
    BookModelPreflight plan,
    BookAssistantBudget limits,
    CancellationToken token,
  ) => _work(token, (active) {
    return assistant
        .open(authorization, plan, _checkText)
        .setLimits(limits, active);
  });

  Future<T> _work<T>(
    CancellationToken caller,
    Future<T> Function(CancellationToken) action,
  ) => withLinkedCancellation(
    reader,
    caller,
    (active) => books.runChapterModelWork(active, action),
  );

  BookAssistantUsageStore _accounting(BookModelPreflight plan) =>
      BookAssistantUsageStore(
        books.store,
        'model-${plan.binding!.service!.id}',
        assistant.budget,
      );

  void _checkScope() {
    reader.check();
    if (books.closing || !allowed() || books.store.vault.isPrivate(book.id)) {
      throw const RequestCancelled();
    }
    books.requireBook(book, chapter);
  }

  void _checkText(String text) {
    _checkScope();
    if (!books.policy.textAllowed(text)) throw const ContentBlocked();
  }

  Future<BookReadingSnapshot> _verified(CancellationToken token) async {
    _checkScope();
    await validateWhole?.call(token);
    token.check();
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).read(book, chapter, token);
    _checkScope();
    if (snapshot.chapter.displayVersion != displayVersion) {
      throw const FormatException('本章显示版本已变化，请重新准备翻译');
    }
    return snapshot;
  }

  BookModelAuthorization _authorization(
    VersionAnchor original, [
    Future<BookReadingSnapshot> Function()? lookup,
  ]) => BookModelAuthorization(
    defaults: defaults,
    policy: policy,
    store: books.store,
    book: book,
    selection: original,
    checkScope: _checkScope,
    runWithinScope: <T>(action) => _work<T>(reader, (_) => action()),
    validateSource: () async {
      final snapshot = await (lookup?.call() ?? _verified(reader));
      snapshot.locate(original);
      return original;
    },
  );

  Future<ConfiguredTranslationRecipe> _loadRecipe(
    BookModelPreflight plan,
    BookTranslationTask? previous,
    void Function() require,
  ) async {
    const purpose = BookAssistantPurpose.translation;
    final templates = BookPromptTemplates.forBook(books.store, book);
    final template = plan.scene == ModelScene.onlineTranslation
        ? null
        : previous == null
        ? await templates.effective(purpose, require)
        : await templates.byRevision(purpose, previous.promptRevision, require);
    final glossary = await BookTranslationGlossary(
      books.store,
    ).load(book, require, revision: previous?.glossaryRevision);
    return (template: template, glossary: glossary);
  }

  String _targetLanguage(String language) {
    final target = language.trim();
    if (target.isEmpty || target.length > BookReadingAssistant.maxInputLength) {
      throw const FormatException('请输入有效的目标语言');
    }
    _checkText(target);
    return target;
  }

  BookTranslationLanguages _languages(
    BookModelPreflight plan,
    String target,
    String? sourceLanguage,
  ) {
    if (plan.scene == ModelScene.onlineTranslation) {
      return (
        target: BookAzureTranslationRequest.languageCode(
          _targetLanguage(target),
        ),
        source: BookAzureTranslationRequest.sourceCode(sourceLanguage),
      );
    }
    if (sourceLanguage != null) {
      throw const FormatException('源语言代码适用于在线翻译');
    }
    return (target: _targetLanguage(target), source: null);
  }

  Future<ConfiguredChapterDraft> preview(
    BookModelPreflight plan,
    String language,
    CancellationToken caller, {
    BookTranslationTask? previous,
    String? sourceLanguage,
  }) => _work(caller, (token) {
    final languages = _languages(plan, language, sourceLanguage);
    void require() {
      token.check();
      check(plan);
      _checkText(languages.target);
    }

    return books.store.db.transaction(() async {
      require();
      if (previous != null &&
          (previous.providerId !=
                  configuredTranslationProvider(plan.binding)?.id ||
              previous.chapterId != chapter.id ||
              previous.language != languages.target ||
              previous.sourceLanguage != languages.source ||
              previous.displayVersion != displayVersion)) {
        throw const FormatException('任务的原服务或正文显示版本已变化');
      }
      final recipe = await _loadRecipe(plan, previous, require);
      final usage = await _accounting(plan).usage();
      return _previewFromSnapshot(
        plan,
        languages,
        recipe,
        usage,
        await _verified(token),
        token,
        require,
      );
    });
  });

  Future<ConfiguredChapterDraft> _previewFromSnapshot(
    BookModelPreflight plan,
    BookTranslationLanguages languages,
    ConfiguredTranslationRecipe recipe,
    BookAssistantUsage usage,
    BookReadingSnapshot source,
    CancellationToken token,
    void Function() require,
  ) async {
    BookReadingSnapshot? snapshot = source;
    // Pending reviews revalidate from storage after preparing their requests.
    try {
      return await _prepareDraft(
        plan,
        languages,
        recipe,
        usage,
        token,
        require,
        () async => snapshot ?? await _verified(reader),
      );
    } finally {
      snapshot = null;
    }
  }

  Future<ConfiguredChapterDraft> _prepareDraft(
    BookModelPreflight plan,
    BookTranslationLanguages languages,
    ConfiguredTranslationRecipe recipe,
    BookAssistantUsage usage,
    CancellationToken token,
    void Function() require,
    Future<BookReadingSnapshot> Function() lookup,
  ) async {
    final reviewed = <int, _ReviewedChapterBlock>{};
    var remainingRequests = 0, remainingCharacters = 0, windowCharacters = 0;
    var end = 0;
    for (final (index, anchor) in blocks.indexed) {
      require();
      final selection = _select(plan, recipe, anchor, lookup);
      final draft = await selection.preview(
        languages.target,
        token,
        sourceLanguage: languages.source,
      );
      if (draft.requests == 0) {
        if (end == index) end++;
        continue;
      }
      remainingRequests++;
      remainingCharacters += draft.request.characters;
      final nextCharacters = windowCharacters + draft.request.characters;
      if (end == index &&
          usage.requests + reviewed.length < usage.budget.requests &&
          usage.characters + nextCharacters <= usage.budget.characters) {
        reviewed[index] = (selection: selection, draft: draft);
        windowCharacters = nextCharacters;
        end++;
      }
    }
    require();
    return ConfiguredChapterDraft._(
      this,
      plan,
      languages.target,
      languages.source,
      recipe,
      usage,
      (requests: remainingRequests, characters: remainingCharacters),
      end,
      reviewed,
    );
  }

  BookConfiguredSelection _select(
    BookModelPreflight plan,
    ConfiguredTranslationRecipe recipe,
    VersionAnchor original, [
    Future<BookReadingSnapshot> Function()? lookup,
  ]) => assistant.open(
    _authorization(original, lookup),
    plan,
    _checkText,
    chapterRecipe: recipe,
    chapterContext: chapterContext,
  );

  Future<bool> run(
    ConfiguredChapterDraft draft,
    CancellationToken caller, {
    required Future<bool> Function() canDispatch,
    required void Function(BookTranslationProgress) report,
    required void Function(BookTranslationTask) started,
  }) => _work(caller, (token) async {
    if (!identical(this, draft._scope) || !draft.canRun || draft._started) {
      throw const FormatException('请重新核对本章请求及剩余额度');
    }
    await _validate(draft.plan, token);
    final key = (books.store, book.id, draft.language);
    if (!_active.add(key)) throw const FormatException('本章已有同语言翻译在运行');
    draft._started = true;
    void require() {
      token.check();
      check(draft.plan);
    }

    try {
      await BookTranslationTasks(books.store).track(
        book: book,
        chapters: [chapter],
        whole: false,
        provider: configuredTranslationProvider(draft.plan.binding)!.id,
        language: draft.language,
        sourceLanguage: draft.sourceLanguage,
        check: require,
        work: _blocksFor(draft, token, canDispatch).map(
          (block) => (
            chapter: chapter,
            chapterIndex: 0,
            chapterCount: 1,
            block: block,
          ),
        ),
        report: report,
        glossaryRevision: draft._recipe.glossary.revision,
        promptRevision: draft._recipe.template?.id,
        displayVersion: displayVersion,
        allowIncomplete: true,
        started: started,
      );
      return draft.complete;
    } finally {
      _active.remove(key);
    }
  });

  Stream<BookTranslationBlock> _blocksFor(
    ConfiguredChapterDraft draft,
    CancellationToken token,
    Future<bool> Function() canDispatch,
  ) async* {
    for (var index = 0; index < draft._end; index++) {
      token.check();
      check(draft.plan);
      final anchor = blocks[index];
      final reviewed = draft._requests[index];
      final selection =
          reviewed?.selection ?? _select(draft.plan, draft._recipe, anchor);
      final request =
          reviewed?.draft ??
          await selection.preview(
            draft.language,
            token,
            sourceLanguage: draft.sourceLanguage,
          );
      if (reviewed == null && request.requests != 0) {
        throw const FormatException('已保存结果已变化，请重新核对本章请求');
      }
      final reply = await selection.execute(
        request,
        token,
        canDispatch: canDispatch,
      );
      token.check();
      selection.checkReply(reply);
      yield (
        original: anchor,
        translated: reply.result.text,
        index: index,
        total: blocks.length,
      );
    }
  }
}

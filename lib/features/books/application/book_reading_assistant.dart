import 'dart:async';
import 'dart:convert';

import '../../../core/network/cancellation_token.dart';
import '../../../core/persistence/app_database.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../settings/data/model_service_store.dart';
import '../../supervision/application/external_sharing_policy.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/book_assistant_usage_store.dart';
import '../data/book_store.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_chapter_writing.dart';
import '../domain/book_prompt_template.dart';
import '../domain/book_question_answer.dart';
import '../domain/book_text_version.dart';
import '../domain/book_work_outline.dart';
import '../domain/book_work_stage_draft.dart';
import '../domain/book_work_trial_direction.dart';
import '../domain/book_story_candidate.dart';
import 'book_model_authorization.dart';
import 'book_model_transport.dart';
import 'book_prompt_templates.dart';
import 'book_summary_synthesis.dart';
import 'book_text_model_request.dart';
import 'book_translation_context.dart';
import 'book_translation_glossary.dart';
import 'book_work_trial_context.dart';
import 'extractive_book_assistant.dart';

part 'book_assistant_records.dart';
part 'book_configured_assistant.dart';
part 'book_local_summary_batch.dart';

/// Runs one local request at a time for each exact selection and input.
/// Reserving usage and recording pending work precede execution. Retrying a
/// pending entry uses the same prompt ID and charges its next attempt.
final class BookReadingAssistant {
  BookReadingAssistant(
    this.provider, {
    this.budget = const BookAssistantBudget(),
    this.supportsCustomPrompts = true,
    Iterable<BookAssistantPurpose> purposes = const {
      BookAssistantPurpose.translation,
      BookAssistantPurpose.question,
      BookAssistantPurpose.terminology,
      BookAssistantPurpose.summary,
      BookAssistantPurpose.creative,
    },
  }) : _purposes = Set.unmodifiable(purposes) {
    if (!RegExp(r'^[a-zA-Z0-9._-]{1,96}$').hasMatch(provider.id) ||
        budget.requests < 1 ||
        budget.characters < 1 ||
        _purposes.isEmpty) {
      throw const FormatException('本机助手配置无效');
    }
  }

  final LocalBookAssistantProvider provider;
  final BookAssistantBudget budget;
  final bool supportsCustomPrompts;
  final Set<BookAssistantPurpose> _purposes;

  bool supports(BookAssistantPurpose purpose) =>
      purpose != BookAssistantPurpose.stageOutline &&
      _purposes.contains(purpose);

  Iterable<BookAssistantPurpose> get excerptPurposes =>
      _purposes.where((purpose) => !purpose.workOnly);
  final _running = <(BookStore, String), Future<BookAssistantResult>>{};
  static const maxInputLength = 500;
  static const maxQuoteLength = 12000;
  static const chapterBlockLength = 4000;
  static const maxTermCharacters = 4000;

  Future<BookPromptTemplate?> activeTemplate(
    BookStore store,
    Book book,
    BookAssistantPurpose purpose,
    void Function() check, {
    BookPromptOverride? selection,
  }) => supportsCustomPrompts
      ? BookPromptTemplates.forBook(
          store,
          book,
        ).resolve(purpose, selection, check)
      : Future.value();

  Future<BookAssistantResult> run({
    required BookStore store,
    required Book book,
    required VersionAnchor selection,
    required BookAssistantPurpose purpose,
    required String input,
    required CancellationToken token,
    required void Function(String) check,
    required Future<void> Function() validateSource,
    Future<void> Function()? beforeDispatch,
    List<BookAssistantTerm> glossary = const [],
    BookPromptTemplate? promptTemplate,
    BookWorkTrialContext? storyContext,
    ChapterWritingPrompt? chapterWriting,
  }) async {
    if (!supports(purpose)) throw const FormatException('当前本机助手未提供此功能');
    final prompt = _assistantPrompt(
      book: book,
      selection: selection,
      namespace: provider.id,
      purpose: purpose,
      input: input,
      glossary: glossary,
      template: promptTemplate,
      customPrompts: supportsCustomPrompts,
      storyContext: storyContext,
      chapterWriting: chapterWriting,
    );
    final vault = store.vault;
    await vault.ensureLoaded();
    final private = vault.isPrivate(book.id);
    final session = private ? vault.captureSession() : null;
    void require() {
      token.check();
      if (private != vault.isPrivate(book.id)) throw const ContentBlocked();
      if (session != null) vault.checkSession(session);
      check(prompt.quote);
      check(prompt.input);
      for (final term in prompt.glossary) {
        check(term.source);
        check(term.translation);
      }
      if (prompt.renderedPrompt case final rendered?) check(rendered);
    }

    require();
    final key = (store, prompt.id);
    final current = _running[key];
    if (current != null) {
      final result = await current;
      require();
      await validateSource();
      require();
      _checkAssistantResult(purpose, result.text, selection, check);
      return result;
    }
    final job = _execute(
      store,
      book,
      selection,
      prompt,
      token,
      require,
      check,
      validateSource,
      beforeDispatch,
    );
    _running[key] = job;
    try {
      return await job;
    } finally {
      _running.remove(key);
    }
  }

  String? renderCustomPrompt(
    BookAssistantPurpose purpose,
    String quote,
    String input,
    List<BookAssistantTerm> glossary,
    BookPromptTemplate? template,
  ) => _renderCustomPrompt(
    purpose,
    quote,
    input,
    glossary,
    template,
    supportsCustomPrompts,
  );

  Future<BookAssistantResult> _execute(
    BookStore store,
    Book book,
    VersionAnchor selection,
    BookAssistantPrompt prompt,
    CancellationToken token,
    void Function() require,
    void Function(String) check,
    Future<void> Function() validateSource,
    Future<void> Function()? beforeDispatch,
  ) async {
    final records = _BookAssistantRecords(store);
    final accounting = BookAssistantUsageStore(store, provider.id, budget);
    final cached = await store.db.atomic(
      () async {
        require();
        await validateSource();
        require();
        if ((await records.read(book, prompt))?.result case final result?) {
          _checkAssistantResult(prompt.purpose, result, selection, check);
          return result;
        }
        await beforeDispatch?.call();
        require();
        store.db.beforeCommit(require);
        await accounting.reserve(
          prompt.characters,
          limitMessage: '已达到本机助手今日用量上限',
        );
        await records.save(book, prompt);
        return null;
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
    require();
    if (cached != null) return _result(prompt, selection, cached);

    await validateSource();
    await beforeDispatch?.call();
    require();
    final output = (await provider.complete(prompt, token)).trim();
    if (output.isEmpty || output.length > _maxAssistantResultLength) {
      throw const FormatException('本机助手返回的内容为空或过长');
    }
    void requireOutput() {
      require();
      _checkAssistantResult(prompt.purpose, output, selection, check);
    }

    requireOutput();
    await store.db.atomic(
      () async {
        await validateSource();
        requireOutput();
        store.db.beforeCommit(requireOutput);
        await records.save(book, prompt, result: output);
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
    requireOutput();
    return _result(prompt, selection, output);
  }

  Future<BookAssistantUsage> usage(BookStore store) =>
      BookAssistantUsageStore(store, provider.id, budget).usage();

  Future<void> setUsageLimits(
    BookStore store,
    BookAssistantBudget limits,
    void Function() check,
  ) => BookAssistantUsageStore(
    store,
    provider.id,
    budget,
  ).setLimits(limits, check);
}

BookAssistantPrompt _assistantPrompt({
  required Book book,
  required VersionAnchor selection,
  required String namespace,
  required BookAssistantPurpose purpose,
  required String input,
  required List<BookAssistantTerm> glossary,
  required BookPromptTemplate? template,
  bool customPrompts = true,
  BookWorkTrialContext? storyContext,
  ChapterWritingPrompt? chapterWriting,
}) {
  final value = input.trim();
  if (selection.quote.isEmpty ||
      selection.quote.length > BookReadingAssistant.maxQuoteLength ||
      value.isEmpty ||
      value.length > BookReadingAssistant.maxInputLength) {
    throw const FormatException('请输入有效的问题或目标语言，并缩小选区后重试');
  }
  if (glossary.isNotEmpty &&
      (purpose != BookAssistantPurpose.translation ||
          BookAssistantPrompt.termCharacters(glossary) >
              BookReadingAssistant.maxTermCharacters)) {
    throw const FormatException('选区的术语超过单次用量，请缩小翻译范围');
  }
  if ((purpose == BookAssistantPurpose.creativeDirections ||
              purpose == BookAssistantPurpose.stageOutline) &&
          storyContext == null ||
      storyContext != null &&
          (!purpose.isCreative || storyContext.uncheckedLocked != 0)) {
    throw const FormatException('请先核对本次使用的锁定设定');
  }
  if (chapterWriting != null) {
    if (purpose != BookAssistantPurpose.creative ||
        selection != chapterWriting.primary ||
        chapterWriting.characters > BookReadingAssistant.maxQuoteLength ||
        template != null ||
        glossary.isNotEmpty) {
      throw const FormatException('请重新核对章节写作范围');
    }
    const version = 'chapter-writing-v1';
    return BookAssistantPrompt(
      id: versionTextDigest(
        jsonEncode([book.id, namespace, version, chapterWriting.digest, value]),
      ),
      purpose: purpose,
      template: version,
      quote: selection.quote,
      input: value,
      renderedPrompt: chapterWriting.render(value),
    );
  }
  final base = switch (purpose) {
    BookAssistantPurpose.terminology => 'selection-terms-v1',
    BookAssistantPurpose.summary => 'selection-summary-v1',
    BookAssistantPurpose.creative => 'selection-rewrite-v1',
    BookAssistantPurpose.creativeDirections =>
      'selection-rewrite-directions-v1',
    BookAssistantPurpose.stageOutline => 'work-outline-v1',
    BookAssistantPurpose.storyFacts => 'selection-story-facts-v1',
    BookAssistantPurpose.translation when glossary.isNotEmpty =>
      'selection-translation-glossary-v1',
    _ => 'selection-v1',
  };
  final revision = template == null ? base : '$base:${template.id}';
  final custom = _renderCustomPrompt(
    purpose,
    selection.quote,
    value,
    glossary,
    template,
    customPrompts,
  );
  final rendered = storyContext == null
      ? custom
      : storyContext.appendTo(
          custom ??
              BookPromptTemplate.render(
                purpose: purpose,
                quote: selection.quote,
                input: value,
                glossary: glossary,
              ),
        );
  final id = versionTextDigest(
    jsonEncode([
      book.id,
      namespace,
      revision,
      purpose.name,
      selection.chapterId,
      selection.paragraphId,
      selection.displayVersion,
      selection.start,
      selection.end,
      selection.paragraphDigest,
      value,
      if (glossary.isNotEmpty)
        [
          for (final term in glossary) [term.source, term.translation],
        ],
      if (storyContext != null) ['story-v1', storyContext.digest],
    ]),
  );
  return BookAssistantPrompt(
    id: id,
    purpose: purpose,
    template: revision,
    quote: selection.quote,
    input: value,
    glossary: List.unmodifiable(glossary),
    renderedPrompt: rendered,
  );
}

String? _renderCustomPrompt(
  BookAssistantPurpose purpose,
  String quote,
  String input,
  List<BookAssistantTerm> glossary,
  BookPromptTemplate? template,
  bool enabled,
) {
  if (template == null) return null;
  if (!enabled) throw const FormatException('当前助手使用固定的本机规则');
  return BookPromptTemplate.render(
    purpose: purpose,
    quote: quote,
    input: input,
    glossary: glossary,
    template: template,
  );
}

part of 'book_reading_assistant.dart';

/// An in-process provider. It receives no credential and does not open sockets.
typedef LocalChatCompletion =
    Future<String> Function(
      OpenAiChatRequest request,
      String requestId,
      CancellationToken cancellation,
    );

enum BookConfiguredRequestState { newRequest, pending, saved }

typedef _PendingModelRequest = ({
  String promptId,
  String? templateId,
  String glossaryRevision,
  String bodyDigest,
});

typedef BookConfiguredReply = ({
  BookAssistantResult result,
  ModelTokenUsage? tokens,
});

typedef ConfiguredTranslationRecipe = ({
  BookPromptTemplate? template,
  BookGlossarySnapshot glossary,
});
typedef ConfiguredWorkStageRecipe = ({
  BookPromptTemplate? template,
  String material,
  String planId,
});
typedef ConfiguredWorkOutlineRecipe = ({int first, int last, String material});
typedef ConfiguredWorkStageJournal = ({
  Future<void> Function(void Function()) reserve,
  Future<void> Function(void Function()) complete,
});

final class BookConfiguredRequestPreview {
  const BookConfiguredRequestPreview._(
    this._selection,
    this._prompt,
    this._rendered,
    this.request,
    this.state,
    this.usage,
    this._attempt,
    this._recipe,
    this._resumed,
  );

  final BookConfiguredSelection _selection;
  final BookAssistantPrompt _prompt;
  final String _rendered;
  final BookTextModelRequest request;
  final BookConfiguredRequestState state;
  final BookAssistantUsage usage;
  final int _attempt;
  final _PendingModelRequest _recipe;
  final _PendingModelRequest? _resumed;

  BookConfiguredSelection get selection => _selection;
  String get input => _prompt.input;

  String? get sourceLanguage => switch (request) {
    BookAzureTranslationRequest(:final source) => source,
    _ => null,
  };
  int get requests => state == BookConfiguredRequestState.saved ? 0 : 1;
  bool get sendsToService => _selection.sendsToService;
  Iterable<String> get contextChapters =>
      _selection._context?.summaries.map((summary) => summary.chapter.title) ??
      const [];
  bool get withinBudget =>
      requests == 0 ||
      usage.requests < usage.budget.requests &&
          usage.characters + request.characters <= usage.budget.characters;
}

final class BookConfiguredAssistant {
  BookConfiguredAssistant({
    this.completeLocally,
    this.transport,
    this.budget = const BookAssistantBudget(),
  }) {
    if (budget.requests < 1 || budget.characters < 1) {
      throw const FormatException('模型用量上限无效');
    }
  }

  final LocalChatCompletion? completeLocally;
  final BookModelTransport? transport;
  final BookAssistantBudget budget;
  final _active = <(AppDatabase, String)>{};

  bool _usesFixture(ModelServiceProtocol protocol) =>
      protocol == ModelServiceProtocol.openAiCompatible &&
      completeLocally != null;

  bool canExecuteWith(ModelServiceProtocol protocol) =>
      _usesFixture(protocol) || transport != null;

  bool supports(
    BookModelPreflight plan, {
    BookWorkTrialContext? storyContext,
    bool extractStoryFacts = false,
    bool summarizeVolume = false,
    ChapterWritingPrompt? chapterWriting,
  }) {
    final protocol = plan.binding?.service?.protocol;
    return plan.permission == ExternalSharingDecision.allowed &&
        protocol != null &&
        plan.scene.supports(protocol) &&
        BookTextModelRequest.versionFor(protocol) != null &&
        (plan.scene == ModelScene.rewrite) ==
            (storyContext != null || chapterWriting != null) &&
        (chapterWriting == null || storyContext == null) &&
        (plan.scene == ModelScene.memoryReview) == extractStoryFacts &&
        (plan.scene == ModelScene.summary) == summarizeVolume &&
        _purpose(plan.scene) != null;
  }

  BookConfiguredSelection open(
    BookModelAuthorization authorization,
    BookModelPreflight plan,
    void Function(String) checkText, {
    ConfiguredTranslationRecipe? chapterRecipe,
    BookTranslationContext? chapterContext,
    BookWorkTrialContext? storyContext,
    ConfiguredWorkStageRecipe? stageRecipe,
    ConfiguredWorkOutlineRecipe? outlineRecipe,
    Iterable<BookQuestionExchange>? questionHistory,
    bool suggestDirections = false,
    bool extractStoryFacts = false,
    bool wholeChapterRewrite = false,
    ChapterWritingPrompt? chapterWriting,
    BookPromptOverride? rewritePrompt,
    void Function(String)? validateRewrite,
  }) {
    if (!supports(
          plan,
          storyContext: storyContext,
          chapterWriting: chapterWriting,
          extractStoryFacts: extractStoryFacts,
          summarizeVolume: authorization.summaryScope != null,
        ) ||
        suggestDirections && plan.scene != ModelScene.rewrite ||
        outlineRecipe != null &&
            (suggestDirections || plan.scene != ModelScene.rewrite)) {
      throw const FormatException('所选配置暂不支持此请求');
    }
    final purpose = outlineRecipe != null
        ? BookAssistantPurpose.stageOutline
        : suggestDirections
        ? BookAssistantPurpose.creativeDirections
        : _purpose(plan.scene)!;
    if (chapterWriting != null &&
        (purpose != BookAssistantPurpose.creative ||
            stageRecipe != null ||
            outlineRecipe != null ||
            rewritePrompt != null ||
            authorization.selection != chapterWriting.primary)) {
      throw const FormatException('章节写作需要核对当前材料');
    }
    if (chapterRecipe != null && purpose != BookAssistantPurpose.translation) {
      throw const FormatException('此章节任务仅用于翻译');
    }
    if (stageRecipe != null && purpose != BookAssistantPurpose.creative) {
      throw const FormatException('阶段正文仅用于创意改写');
    }
    if (questionHistory != null && purpose != BookAssistantPurpose.question) {
      throw const FormatException('会话历史仅用于阅读问答');
    }
    if (authorization.questionScope != null && questionHistory == null) {
      throw const FormatException('请选择跨章问答的会话范围');
    }
    if ((wholeChapterRewrite ||
            rewritePrompt != null ||
            validateRewrite != null) &&
        purpose != BookAssistantPurpose.creative) {
      throw const FormatException('整章或指定模板需要选择改写用途');
    }
    if (validateRewrite != null &&
        (storyContext == null ||
            wholeChapterRewrite ||
            rewritePrompt == null ||
            rewritePrompt.revision != null)) {
      throw const FormatException('随读修正需要前文设定和局部改写指令');
    }
    if (stageRecipe != null && rewritePrompt != null) {
      throw const FormatException('阶段写作已固定提示词版本');
    }
    if (chapterContext != null &&
        (chapterRecipe == null || plan.scene == ModelScene.onlineTranslation)) {
      throw const FormatException('前章摘要仅用于整书翻译');
    }
    authorization.checkAllowed(plan);
    return BookConfiguredSelection._(
      this,
      authorization,
      plan,
      purpose,
      checkText,
      chapterRecipe,
      chapterContext,
      storyContext,
      stageRecipe,
      outlineRecipe,
      questionHistory == null ? null : BookQuestionHistory(questionHistory),
      wholeChapterRewrite || chapterWriting != null,
      chapterWriting,
      rewritePrompt,
      validateRewrite,
    );
  }

  static BookAssistantPurpose? _purpose(ModelScene scene) => switch (scene) {
    ModelScene.translation ||
    ModelScene.onlineTranslation => BookAssistantPurpose.translation,
    ModelScene.question => BookAssistantPurpose.question,
    ModelScene.summary => BookAssistantPurpose.summary,
    ModelScene.rewrite => BookAssistantPurpose.creative,
    ModelScene.memoryReview => BookAssistantPurpose.storyFacts,
    _ => null,
  };
}

final class BookConfiguredSelection {
  BookConfiguredSelection._(
    this._assistant,
    this.authorization,
    this.plan,
    this.purpose,
    this._checkText,
    this._chapterRecipe,
    this._context,
    this._storyContext,
    this._stageRecipe,
    this._outlineRecipe,
    this._questionHistory,
    this._wholeChapterRewrite,
    this.chapterWriting,
    this._rewritePrompt,
    this._validateRewrite,
  );

  final BookConfiguredAssistant _assistant;
  final BookModelAuthorization authorization;
  final BookModelPreflight plan;
  final BookAssistantPurpose purpose;
  final void Function(String) _checkText;
  final ConfiguredTranslationRecipe? _chapterRecipe;
  final BookTranslationContext? _context;
  final BookWorkTrialContext? _storyContext;
  final ConfiguredWorkStageRecipe? _stageRecipe;
  final ConfiguredWorkOutlineRecipe? _outlineRecipe;
  final BookQuestionHistory? _questionHistory;
  final bool _wholeChapterRewrite;
  final ChapterWritingPrompt? chapterWriting;
  final BookPromptOverride? _rewritePrompt;
  final void Function(String)? _validateRewrite;
  ModelService get service => plan.binding!.service!;
  bool get onlineTranslation => plan.scene == ModelScene.onlineTranslation;
  VersionAnchor get selection => authorization.selection;
  BookQuestionScope? get questionScope => authorization.questionScope;
  BookSummarySynthesis? get summaryScope => authorization.summaryScope;
  bool get hasReviewedSources => questionScope != null || summaryScope != null;
  BookAssistantBudget get budget => _assistant.budget;
  bool get canExecute => _assistant.canExecuteWith(service.protocol);
  bool get sendsToService =>
      !_assistant._usesFixture(service.protocol) &&
      _assistant.transport != null;
  BookStore get _store => authorization.store;
  Book get _book => authorization.book;
  late final _records = _BookAssistantRecords(_store);
  late final _accounting = BookAssistantUsageStore(
    _store,
    'model-${service.id}',
    budget,
  );
  String _namespace(String? sourceLanguage) {
    final configuration =
        '${BookTextModelRequest.versionFor(service.protocol)}:${plan.binding!.choice.signature}';
    final binding = onlineTranslation
        ? '$configuration:source:${sourceLanguage ?? "auto"}'
        : configuration;
    if (chapterWriting case final writing?) {
      return '$binding:chapter-writing-v1:${writing.digest}';
    }
    if (_validateRewrite != null) {
      return '$binding:read-along-v1:${_storyContext!.digest}';
    }
    if (summaryScope case final scope?) {
      return '$binding:volume-summary-v1:${scope.digest}';
    }
    if (_questionHistory case final history?) {
      if (questionScope case final scope?) {
        return '$binding:question-chapters-v1:${scope.digest}:${history.digest}';
      }
      return '$binding:question-citations-v1:${history.digest}';
    }
    if (_storyContext case final story?) {
      if (_outlineRecipe case final outline?) {
        return '$binding:work-outline-v1:${story.digest}:${versionTextDigest(outline.material)}';
      }
      final stage = _stageRecipe;
      final override = _rewritePrompt;
      final explicit = override == null
          ? ''
          : ':template:${override.revision ?? 'built-in'}';
      return stage == null
          ? '$binding:${_wholeChapterRewrite ? 'chapter-rewrite-v1' : 'work-trial-v1'}:${story.digest}$explicit'
          : '$binding:work-stage-v1:${stage.planId}:${story.digest}:${versionTextDigest(stage.material)}';
    }
    final recipe = _chapterRecipe;
    if (recipe == null) return binding;
    final chapter =
        '$binding:chapter-v1:${recipe.template?.id ?? ''}:${recipe.glossary.revision}';
    final context = _context;
    return context == null ? chapter : '$chapter:context-v1:${context.digest}';
  }

  void check() {
    authorization.checkAllowed(plan);
    if (questionScope case final scope?) {
      scope.checkText(_checkText);
    } else if (summaryScope case final scope?) {
      scope.checkText(_checkText);
    } else {
      _checkText(selection.quote);
    }
    _questionHistory?.check(selection, _checkText, sources: questionScope);
  }

  BookConfiguredSelection questionTurn(Iterable<BookQuestionExchange> history) {
    if (_questionHistory == null) throw const FormatException('请从阅读问答开始');
    check();
    return _assistant.open(
      authorization,
      plan,
      _checkText,
      questionHistory: history,
    );
  }

  BookQuestionAnswer questionAnswer(String text) {
    if (_questionHistory == null) throw const FormatException('请从阅读问答开始');
    final answer = BookQuestionAnswer.decode(
      text,
      selection,
      sources: questionScope,
    );
    checkQuestionAnswer(answer);
    return answer;
  }

  void checkQuestionAnswer(BookQuestionAnswer answer) {
    check();
    answer.check(selection, _checkText, sources: questionScope);
  }

  void checkQuestionExchange(BookQuestionExchange exchange) {
    checkQuestionAnswer(exchange.answer);
    _checkText(exchange.question);
  }

  void checkPreview(BookConfiguredRequestPreview draft) {
    if (!identical(draft._selection, this)) {
      throw const FormatException('请确认当前选区的请求内容');
    }
    _checkPrompt(draft._prompt, draft._rendered);
  }

  void _checkPrompt(BookAssistantPrompt prompt, String rendered) {
    check();
    _checkText(prompt.input);
    _checkText(rendered);
    for (final term in prompt.glossary) {
      _checkText(term.source);
      _checkText(term.translation);
    }
  }

  void checkReply(BookConfiguredReply reply) {
    check();
    _checkReplyText(reply.result.text);
  }

  void _checkReplyText(String text) {
    _checkAssistantResult(purpose, text, selection, _checkText);
    _validateRewrite?.call(text);
    if (_questionHistory != null) questionAnswer(text);
    if (summaryScope case final scope?) {
      BookSummarySynthesisAnswer.decode(text, scope);
    }
    if (_stageRecipe != null) {
      BookWorkStageDraft.decode(text, selection, _checkText);
    }
    if (_outlineRecipe case final outline?) {
      BookWorkOutline.decode(
        text,
        first: outline.first,
        last: outline.last,
        check: _checkText,
      );
    }
  }

  Future<void> revalidate() async {
    await authorization.validateAllowed(plan);
    check();
  }

  Future<BookConfiguredRequestPreview> preview(
    String input,
    CancellationToken token, {
    String? sourceLanguage,
  }) => _store.db.transaction(() async {
    final target = onlineTranslation
        ? BookAzureTranslationRequest.languageCode(input)
        : input;
    final source = _sourceLanguage(sourceLanguage);
    void require() {
      token.check();
      check();
      _checkText(target);
    }

    require();
    await revalidate();
    final resumed = await _readPending(target, source);
    final (:template, glossary: terms) = await _previewRecipe(resumed, require);
    final (:prompt, :rendered) = _renderPrompt(target, template, terms, source);
    _checkText(rendered);
    final request = onlineTranslation
        ? BookAzureTranslationRequest(
            address: service.endpoint,
            text: rendered,
            target: target,
            source: source,
          )
        : BookTextModelRequest.forService(
            service,
            rendered,
            reasoning: plan.binding!.choice.reasoning,
            completionTokens:
                _chapterRecipe == null &&
                    _stageRecipe == null &&
                    _outlineRecipe == null &&
                    _questionHistory == null &&
                    summaryScope == null &&
                    !_wholeChapterRewrite
                ? BookTextModelRequest.selectionTokenLimit
                : BookTextModelRequest.chapterTokenLimit,
          );
    final recipe = (
      promptId: prompt.id,
      templateId: template?.id,
      glossaryRevision: terms.revision,
      bodyDigest: versionTextDigest(
        jsonEncode([request.endpoint.toString(), request.jsonBody]),
      ),
    );
    if (resumed != null && recipe != resumed) {
      throw const FormatException('历史请求内容已变化，无法继续原任务');
    }
    final prior = await _records.read(_book, prompt);
    if (resumed != null &&
        (prior == null || prior.result != null || prior.attempt < 1)) {
      throw const FormatException('待恢复模型任务记录损坏');
    }
    final usage = await _accounting.usage();
    require();
    final draft = BookConfiguredRequestPreview._(
      this,
      prompt,
      rendered,
      request,
      prior == null
          ? BookConfiguredRequestState.newRequest
          : prior.result == null
          ? BookConfiguredRequestState.pending
          : BookConfiguredRequestState.saved,
      usage,
      prior?.attempt ?? 0,
      recipe,
      resumed,
    );
    checkPreview(draft);
    return draft;
  });

  String? _sourceLanguage(String? value) {
    if (onlineTranslation) {
      final source = BookAzureTranslationRequest.sourceCode(value);
      if (source != null) _checkText(source);
      return source;
    }
    if (value != null) throw const FormatException('源语言代码适用于在线翻译');
    return null;
  }

  Future<BookSummarySynthesisAnswer?> readSavedSummary(
    CancellationToken token,
  ) async {
    final scope = summaryScope;
    if (scope == null) throw const FormatException('请从提要范围读取保存的摘要');
    final draft = await preview(scope.input, token);
    if (draft.state != BookConfiguredRequestState.saved) return null;
    final reply = await execute(draft, token, canDispatch: () async => false);
    return BookSummarySynthesisAnswer.decode(reply.result.text, scope);
  }

  Future<ConfiguredTranslationRecipe> _previewRecipe(
    _PendingModelRequest? resumed,
    void Function() require,
  ) async {
    if (_chapterRecipe case final chapter?) return chapter;
    if (_stageRecipe case final stage?) {
      return (template: stage.template, glossary: BookGlossarySnapshot.empty);
    }
    if (onlineTranslation || chapterWriting != null) {
      return (template: null, glossary: BookGlossarySnapshot.empty);
    }
    final templates = BookPromptTemplates.forBook(_store, _book);
    final template = resumed == null
        ? await templates.resolve(purpose, _rewritePrompt, require)
        : await templates.byRevision(purpose, resumed.templateId, require);
    final terms = purpose == BookAssistantPurpose.translation
        ? await BookTranslationGlossary(
            _store,
          ).load(_book, require, revision: resumed?.glossaryRevision)
        : BookGlossarySnapshot.empty;
    return (template: template, glossary: terms);
  }

  /// Reopens a completed result using the frozen chapter recipe.
  Future<String> readSavedTranslation(
    String language,
    CancellationToken token, {
    String? sourceLanguage,
  }) => _store.db.transaction(() async {
    final recipe = _chapterRecipe;
    if (recipe == null) throw const FormatException('缺少已保存的章节翻译配置');
    token.check();
    await revalidate();
    final source = _sourceLanguage(sourceLanguage);
    final (:prompt, :rendered) = _renderPrompt(
      language,
      recipe.template,
      recipe.glossary,
      source,
    );
    _checkPrompt(prompt, rendered);
    final prior = await _records.read(_book, prompt);
    final pending = await _readPending(language, source);
    token.check();
    _checkPrompt(prompt, rendered);
    final text = prior?.result;
    if (text == null || pending != null) {
      throw const FormatException('已完成章节缺少可核对的译文段落');
    }
    _checkText(text);
    return text;
  });

  ({BookAssistantPrompt prompt, String rendered}) _renderPrompt(
    String input,
    BookPromptTemplate? template,
    BookGlossarySnapshot terms,
    String? sourceLanguage,
  ) {
    final prompt = _assistantPrompt(
      book: _book,
      selection: selection,
      namespace: _namespace(sourceLanguage),
      purpose: purpose,
      input: input,
      glossary: onlineTranslation
          ? const []
          : terms.forText(input, selection.quote),
      template: template,
      storyContext: _storyContext,
      chapterWriting: chapterWriting,
    );
    if (onlineTranslation) return (prompt: prompt, rendered: selection.quote);
    if (summaryScope case final scope?) {
      final instructions = BookPromptTemplate.render(
        purpose: purpose,
        quote: scope.isRollup
            ? '见下方 segments 中核对过的分段要点。'
            : '见下方 sources 中的分章摘要。',
        input: prompt.input,
        template: template,
      );
      return (prompt: prompt, rendered: scope.render(instructions));
    }
    if (_questionHistory case final history?) {
      final sources = questionScope;
      final instructions = BookPromptTemplate.render(
        purpose: purpose,
        quote: sources == null ? '见下方 sourceText。' : '见下方 sources。',
        input: '见下方 question。',
        template: template,
      );
      return (
        prompt: prompt,
        rendered: history.render(
          instructions,
          prompt.input,
          selection.quote,
          sources: sources,
        ),
      );
    }
    final instruction =
        prompt.renderedPrompt ??
        BookPromptTemplate.render(
          purpose: prompt.purpose,
          quote: prompt.quote,
          input: prompt.input,
          glossary: prompt.glossary,
        );
    if (_validateRewrite != null) {
      return (
        prompt: prompt,
        rendered: '$instruction\n\n仅输出符合上述冲突检查要求的 JSON 对象，不附加解释或全文。',
      );
    }
    if (_outlineRecipe case final outline?) {
      return (
        prompt: prompt,
        rendered:
            '$instruction\n\n规划章节与阅读片段\n${outline.material}'
            '\n\n${BookWorkOutline.outputContract}',
      );
    }
    if (_stageRecipe case final stage?) {
      return (
        prompt: prompt,
        rendered:
            '$instruction\n\n本阶段经读者选定的提纲与前稿摘要\n${stage.material}'
            '\n\n${BookWorkStageDraft.outputContract}',
      );
    }
    return (
      prompt: prompt,
      rendered: _context?.appendTo(instruction) ?? instruction,
    );
  }

  Future<void> setLimits(BookAssistantBudget limits, CancellationToken token) =>
      _store.db.atomic(() async {
        token.check();
        await revalidate();
        await _accounting.setLimits(limits, () {
          token.check();
          authorization.policy.supervision.require(SensitiveOperation.settings);
          check();
        });
      });

  Future<void> carryStageReply(
    BookConfiguredRequestPreview source,
    BookConfiguredRequestPreview destination,
    CancellationToken token,
  ) async {
    final original = source._selection;
    if (_stageRecipe == null ||
        original._stageRecipe == null ||
        original.plan.binding != plan.binding ||
        original.plan.target != plan.target ||
        original._book.id != _book.id ||
        !identical(original._store.db, _store.db) ||
        source.state != BookConfiguredRequestState.saved ||
        source.request.endpoint != destination.request.endpoint ||
        source.request.jsonBody != destination.request.jsonBody) {
      throw const FormatException('章节请求材料已变化，无法沿用旧稿');
    }
    void require() {
      token.check();
      original.checkPreview(source);
      checkPreview(destination);
    }

    await _store.db.atomic(
      () async {
        require();
        await original.revalidate();
        await revalidate();
        final prior = await _records.read(_book, source._prompt);
        final text = prior?.result;
        if (prior == null || text == null) {
          throw const FormatException('已保存的阶段稿件不可用');
        }
        original._checkReplyText(text);
        _checkReplyText(text);
        final current = await _records.read(_book, destination._prompt);
        if (current != null && current.result != text) {
          throw const FormatException('此章已有其他稿件或在途请求，请回任务页核对');
        }
        require();
        _store.db.beforeCommit(require);
        if (current == null) {
          await _records.linkStageReply(
            _book,
            destination._prompt,
            prior.sourceId,
            text,
          );
        }
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }

  Future<BookConfiguredReply> execute(
    BookConfiguredRequestPreview draft,
    CancellationToken caller, {
    Future<bool> Function()? canDispatch,
    void Function()? onRequestReserved,
    ConfiguredWorkStageJournal? stageJournal,
  }) => withLinkedCancellation(null, caller, (token) async {
    checkPreview(draft);
    if (stageJournal != null && _stageRecipe == null) {
      throw const FormatException('任务进度只适用于阶段写作');
    }
    final key = (_store.db, draft._prompt.id);
    if (!_assistant._active.add(key)) {
      throw const FormatException('同一选区的请求正在运行');
    }
    void invalidate() {
      try {
        checkPreview(draft);
      } catch (_) {
        token.cancel();
      }
    }

    final policy = authorization.policy;
    final vault = _store.vault;
    policy.addListener(invalidate);
    vault.addListener(invalidate);
    final updates = _store.db.changesFor(const {'app_meta'}).listen((_) {
      if (token.isCancelled) return;
      final validation = hasReviewedSources
          ? revalidate()
          : authorization.validateBinding(plan);
      unawaited(
        validation.then<void>((_) {}, onError: (Object _) => token.cancel()),
      );
    });
    try {
      return await _execute(
        draft,
        token,
        canDispatch,
        onRequestReserved,
        stageJournal,
      );
    } finally {
      policy.removeListener(invalidate);
      vault.removeListener(invalidate);
      await updates.cancel();
      _assistant._active.remove(key);
    }
  });

  Future<BookConfiguredReply> _execute(
    BookConfiguredRequestPreview draft,
    CancellationToken token,
    Future<bool> Function()? canDispatch,
    void Function()? onRequestReserved,
    ConfiguredWorkStageJournal? stageJournal,
  ) async {
    final prompt = draft._prompt;
    final attempt = draft._attempt + 1;
    void require() {
      token.check();
      checkPreview(draft);
    }

    Future<void> requireDispatch() async {
      require();
      if (await canDispatch?.call() == false) {
        throw FormatException(switch (purpose) {
          BookAssistantPurpose.question => '当前为计费网络，阅读问答已暂停',
          BookAssistantPurpose.summary => '当前为计费网络，提要综合已暂停',
          BookAssistantPurpose.storyFacts => '当前为计费网络，候选设定提取已暂停',
          BookAssistantPurpose.stageOutline => '当前为计费网络，生成阶段提纲已暂停',
          _ when purpose.isCreative => '当前为计费网络，试写已暂停',
          _ => '当前为计费网络，章节翻译已暂停',
        });
      }
      require();
    }

    final cached = await _reserve(
      draft,
      attempt,
      require,
      requireDispatch,
      onRequestReserved,
      stageJournal,
    );
    await revalidate();
    require();
    if (cached?.result case final text?) {
      _checkReplyText(text);
      return (result: _result(prompt, selection, text), tokens: cached!.tokens);
    }

    Future<void> checkBudgetAndNetwork() async {
      require();
      final usage = await _accounting.usage();
      if (usage.requests > usage.budget.requests ||
          usage.characters > usage.budget.characters) {
        throw const FormatException('模型的今日用量已达到上限');
      }
      await requireDispatch();
    }

    final reply = await _complete(draft.request, prompt.id, token, (
      authorization: authorization,
      plan: plan,
      check: require,
      checkBudgetAndNetwork: checkBudgetAndNetwork,
    ));
    final result = reply.content;
    if (result.length > _maxAssistantResultLength) {
      throw const FormatException('模型回复超过可保存的长度');
    }
    void requireResult() {
      require();
      _checkReplyText(result);
    }

    await _saveResult(
      draft,
      attempt,
      result,
      reply.tokens,
      requireResult,
      stageComplete: stageJournal?.complete,
    );
    await revalidate();
    requireResult();
    return (result: _result(prompt, selection, result), tokens: reply.tokens);
  }

  Future<_AssistantRecord?> _reserve(
    BookConfiguredRequestPreview draft,
    int attempt,
    void Function() require,
    Future<void> Function() requireDispatch,
    void Function()? onRequestReserved,
    ConfiguredWorkStageJournal? stageJournal,
  ) => _store.db.atomic(
    () async {
      require();
      await revalidate();
      final prior = await _records.read(_book, draft._prompt);
      require();
      if (prior?.result case final saved?) {
        if (stageJournal != null) {
          _checkReplyText(saved);
          _store.db.beforeCommit(require);
          await stageJournal.complete(require);
        }
        return prior;
      }
      if (draft.state == BookConfiguredRequestState.saved ||
          (prior?.attempt ?? 0) != draft._attempt ||
          await _readPending(draft._prompt.input, draft.sourceLanguage) !=
              draft._resumed) {
        throw const FormatException('任务状态已变化，请重新预览用量');
      }
      if (!canExecute) throw const FormatException('模型服务尚未接通');
      await requireDispatch();
      _store.db.beforeCommit(require);
      await _accounting.reserve(
        draft.request.characters,
        limitMessage: '模型的今日用量已达到上限',
      );
      if (stageJournal != null) await stageJournal.reserve(require);
      await _records.save(_book, draft._prompt, attempt: attempt);
      await _writePending(
        draft._prompt.input,
        draft.sourceLanguage,
        draft._recipe,
      );
      if (onRequestReserved != null) _store.db.afterCommit(onRequestReserved);
      return null;
    },
    tables: {'app_meta'},
    metadataDomains: {MetadataDomain.books},
  );

  Future<BookTextModelReply> _complete(
    BookTextModelRequest request,
    String id,
    CancellationToken token,
    BookModelDispatch scope,
  ) async {
    final completeLocally = _assistant.completeLocally;
    if (completeLocally == null || request is! OpenAiChatRequest) {
      final response = await _assistant.transport!.complete(
        request,
        scope,
        token,
      );
      return request.readReply(response);
    }
    await revalidate();
    await scope.checkBudgetAndNetwork();
    final cancelled = Completer<String>();
    token.check();
    final unlink = token.listen(
      () => cancelled.completeError(const RequestCancelled()),
    );
    try {
      final body = await Future.any([
        Future.sync(() => completeLocally(request, id, token)),
        cancelled.future,
      ]);
      token.check();
      return request.readReply(body);
    } finally {
      unlink();
    }
  }

  Future<void> _saveResult(
    BookConfiguredRequestPreview draft,
    int attempt,
    String result,
    ModelTokenUsage? tokens,
    void Function() require, {
    Future<void> Function(void Function())? stageComplete,
  }) => _store.db.atomic(
    () async {
      await revalidate();
      require();
      final prompt = draft._prompt;
      final current = await _records.read(_book, prompt);
      if (current == null ||
          current.result != null ||
          current.attempt != attempt ||
          await _readPending(prompt.input, draft.sourceLanguage) !=
              draft._recipe) {
        throw const FormatException('任务状态已变化，未保存本次回复');
      }
      _store.db.beforeCommit(require);
      await _records.save(
        _book,
        prompt,
        result: result,
        attempt: attempt,
        tokens: tokens,
      );
      await _writePending(prompt.input, draft.sourceLanguage, null);
      if (stageComplete != null) await stageComplete(require);
    },
    tables: {'app_meta'},
    metadataDomains: {MetadataDomain.books},
  );

  String _pendingKey(String input, String? sourceLanguage) {
    final id = versionTextDigest(
      jsonEncode([
        _namespace(sourceLanguage),
        purpose.name,
        selection.baseId,
        selection.chapterId,
        selection.displayVersion,
        selection.paragraphId,
        selection.start,
        selection.end,
        selection.paragraphDigest,
        input.trim(),
      ]),
    );
    return 'books_assistant:${_book.id}:pending-model:$id';
  }

  Future<_PendingModelRequest?> _readPending(
    String input,
    String? sourceLanguage,
  ) async {
    final raw = await _store.readBookValue(
      _book,
      _pendingKey(input, sourceLanguage),
    );
    if (raw == null) return null;
    if (raw case {
      'version': 1,
      'prompt': final String promptId,
      'template': final String? templateId,
      'glossary': final String glossaryRevision,
      'body': final String bodyDigest,
    }) {
      final digest = RegExp(r'^[0-9a-f]{64}$');
      if ([
        promptId,
        ?templateId,
        glossaryRevision,
        bodyDigest,
      ].every(digest.hasMatch)) {
        return (
          promptId: promptId,
          templateId: templateId,
          glossaryRevision: glossaryRevision,
          bodyDigest: bodyDigest,
        );
      }
    }
    throw const FormatException('待恢复模型请求记录损坏');
  }

  Future<void> _writePending(
    String input,
    String? sourceLanguage,
    _PendingModelRequest? recipe,
  ) => _store.writeBookValue(
    _book,
    _pendingKey(input, sourceLanguage),
    recipe == null
        ? null
        : {
            'version': 1,
            'prompt': recipe.promptId,
            'template': recipe.templateId,
            'glossary': recipe.glossaryRevision,
            'body': recipe.bodyDigest,
          },
  );
}

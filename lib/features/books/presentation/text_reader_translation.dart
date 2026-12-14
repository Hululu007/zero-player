part of 'book_reader_page.dart';

extension _TextReaderTranslation on _BookReaderPageState {
  Future<void> _openWholeTranslation() => _openChapterTranslation(whole: true);

  Future<void> _openTranslationGlossary() async {
    final token = _token;
    if (!_verifiedChapterReady || token == null) return;
    final allowed = _captureChapterAccess(token);
    final book = widget.book;
    final glossary = BookTranslationGlossary(_books.store);
    void check() {
      if (!allowed()) throw const RequestCancelled();
    }

    void checkTerms(Iterable<BookGlossaryTerm> terms) {
      for (final term in terms) {
        final text = [term.source, term.language, term.translation];
        if (!text.every(_books.policy.textAllowed)) {
          throw const ContentBlocked();
        }
      }
    }

    try {
      final initial = await glossary.load(book, check);
      checkTerms(initial.terms);
      if (!mounted || !allowed()) return;
      _stopAutomation();
      await showBookGlossary(
        context,
        initial: initial,
        allowed: allowed,
        accessChanges: _excerptChanges,
        save: (previous, terms) {
          checkTerms(terms);
          return glossary.save(
            book: book,
            previous: previous,
            terms: terms,
            check: check,
          );
        },
      );
    } on RequestCancelled {
      return;
    } on ContentBlocked {
      if (allowed()) _readerNotice('当前规则限制本书的术语显示');
    } on FormatException catch (error) {
      if (allowed()) _readerNotice(error.message);
    }
  }

  Future<void> _openTranslationTasks() async {
    final token = _token;
    if (!_verifiedChapterReady || token == null) return;
    _stopAutomation();
    final allowed = _captureChapterAccess(token);
    try {
      final records = await BookTranslationTasks(_books.store).list(
        widget.book,
        () {
          if (!allowed()) throw const RequestCancelled();
        },
      );
      final configured =
          await BookConfiguredChapterTranslation.resolveProviders(
            _books,
            widget.book,
            () {
              if (!allowed()) throw const RequestCancelled();
            },
          );
      final assistant = _books.readingAssistant;
      if (!mounted || !allowed()) return;
      final previous = await selectBookTranslationTask(
        context,
        tasks: records,
        chapters: _chapters,
        providers: {
          if (_localChapterTranslation)
            assistant!.provider.id: assistant.provider.label,
          for (final provider in configured.values) provider.id: provider.label,
        },
        allowed: allowed,
        changes: _excerptChanges,
      );
      if (previous != null && allowed()) {
        await _openChapterTranslation(
          whole: previous.whole,
          previous: previous,
        );
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (allowed()) _readerNotice(error.message);
    }
  }

  Future<void> _openChapterTranslation({
    bool whole = false,
    BookTranslationTask? previous,
    String? initialLanguage,
  }) async {
    final token = _token;
    if (!_verifiedChapterReady || token == null) return;
    final id = previous?.chapterId;
    final chapter = id == null
        ? _chapter
        : _chapters.where((item) => item.id == id).firstOrNull;
    if (chapter == null) {
      _readerNotice('该任务的原章节暂不可用');
      return;
    }
    final allowed = _captureChapterAccess(token);
    if (previous == null || previous.configured) {
      final configured = await _resolveChapterTranslationProvider(
        allowed,
        providerId: previous?.providerId,
      );
      if (!mounted || !allowed()) return;
      if (configured != null &&
          (previous == null || configured.id == previous.providerId)) {
        await _openConfiguredTranslation(
          chapter,
          token,
          allowed,
          previous,
          wholeCatalog: whole ? List.unmodifiable(_chapters) : null,
          initialLanguage: initialLanguage,
        );
        return;
      }
      if (previous != null) {
        _readerNotice('原翻译配置暂不可用');
        return;
      }
    }
    final assistant = _books.readingAssistant;
    if (assistant == null ||
        !_localChapterTranslation ||
        (previous != null && previous.providerId != assistant.provider.id)) {
      _readerNotice('请先选择可用的翻译模型');
      return;
    }
    await _showLocalChapterTranslation(
      assistant,
      chapter,
      token,
      allowed,
      whole,
      previous,
      initialLanguage,
    );
  }

  Future<void> _showLocalChapterTranslation(
    BookReadingAssistant assistant,
    BookChapter chapter,
    CancellationToken token,
    bool Function() allowed,
    bool whole,
    BookTranslationTask? previous,
    String? initialLanguage,
  ) async {
    final catalog = whole
        ? List<BookChapter>.unmodifiable(_chapters)
        : [chapter];
    final createSpeech = _books.readerSpeech;
    final translation = BookChapterTranslation(_books, assistant);
    final wholeTranslation = BookWholeTranslation(_books, translation);
    void check(CancellationToken request, [String? language]) {
      request.check();
      if (!allowed()) throw const RequestCancelled();
      if (language != null && !_books.policy.textAllowed(language)) {
        throw const ContentBlocked();
      }
    }

    final glossary = _translationGlossarySelector(previous, check);
    final promptTemplate = _translationPromptSelector(
      assistant,
      previous,
      check,
    );
    BookTranslationTask? completedTask;

    _stopAutomation();
    await showBookChapterTranslation(
      context,
      scopeTitle: whole ? widget.book.title : chapter.title,
      chapterCount: catalog.length,
      provider: assistant.provider.label,
      initialLanguage: previous?.language ?? initialLanguage ?? '简体中文',
      usage: () => assistant.usage(_books.store),
      limitCeiling: assistant.budget,
      setLimits: (limits) =>
          assistant.setUsageLimits(_books.store, limits, () => check(token)),
      estimate: (languages, caller) =>
          withLinkedCancellation(token, caller, (request) async {
            final language = languages.target;
            final measure = whole
                ? wholeTranslation.estimate
                : translation.estimate;
            return measure(
              book: widget.book,
              chapters: catalog,
              language: language,
              token: request,
              check: () => check(request, language),
              glossary: await glossary(language, request),
              promptTemplate: await promptTemplate(language, request),
            );
          }),
      allowed: allowed,
      accessChanges: _excerptChanges,
      adopt: !whole && chapter == _chapter
          ? (language, blocks, caller) {
              final task = completedTask;
              if (task == null) throw const RequestCancelled();
              return _adoptCurrentTranslation(language, blocks, caller, task);
            }
          : null,
      readAloud:
          createSpeech != null && (Platform.isWindows || Platform.isAndroid)
          ? (dialog, progress, blocks) => _readTranslation(
              dialog,
              progress,
              blocks,
              createSpeech,
              allowed,
            )
          : null,
      run: (_, languages, caller, onBlock) =>
          withLinkedCancellation(token, caller, (request) async {
            final language = languages.target;
            await _runTranslationTask(
              translation,
              catalog,
              whole: whole,
              language: language,
              token: request,
              allowed: allowed,
              check: () => check(request, language),
              glossary: await glossary(language, request),
              promptTemplate: await promptTemplate(language, request),
              report: onBlock,
              started: (task) => completedTask = task,
            );
            return true;
          }),
    );
  }

  Future<BookGlossarySnapshot> Function(String, CancellationToken)
  _translationGlossarySelector(
    BookTranslationTask? previous,
    void Function(CancellationToken, [String?]) check,
  ) {
    final terminology = BookTranslationGlossary(_books.store);
    final book = widget.book;
    return (language, request) => terminology.load(
      book,
      () => check(request, language),
      revision: previous?.language == language.trim()
          ? previous?.glossaryRevision ?? BookGlossarySnapshot.empty.revision
          : null,
    );
  }

  Future<BookPromptTemplate?> Function(String, CancellationToken)
  _translationPromptSelector(
    BookReadingAssistant assistant,
    BookTranslationTask? previous,
    void Function(CancellationToken, [String?]) check,
  ) {
    final selected = <String, BookPromptTemplate?>{};
    final book = widget.book;
    final store = _books.store;
    return (language, request) async {
      void require() => check(request, language);
      require();
      final target = language.trim();
      if (selected.containsKey(target)) return selected[target];
      const purpose = BookAssistantPurpose.translation;
      final template = previous != null && previous.language == target
          ? await BookPromptTemplates.forBook(
              store,
              book,
            ).byRevision(purpose, previous.promptRevision, require)
          : await assistant.activeTemplate(store, book, purpose, require);
      require();
      selected[target] = template;
      return template;
    };
  }

  Future<void> _runTranslationTask(
    BookChapterTranslation translation,
    List<BookChapter> chapters, {
    required bool whole,
    required String language,
    required CancellationToken token,
    required bool Function() allowed,
    required void Function() check,
    required BookGlossarySnapshot glossary,
    required BookPromptTemplate? promptTemplate,
    required void Function(BookTranslationProgress) report,
    required void Function(BookTranslationTask) started,
  }) {
    final work = whole
        ? BookWholeTranslation(_books, translation).run(
            book: widget.book,
            catalog: chapters,
            language: language,
            token: token,
            allowed: allowed,
            canDispatch: _canDispatchReaderTask,
            glossary: glossary,
            promptTemplate: promptTemplate,
          )
        : _chapterProgress(
            translation,
            chapters.single,
            language,
            token,
            allowed,
            glossary,
            promptTemplate,
          );
    return BookTranslationTasks(_books.store).track(
      book: widget.book,
      chapters: chapters,
      whole: whole,
      provider: translation.assistant.provider.id,
      language: language,
      check: check,
      work: work,
      report: report,
      glossaryRevision: glossary.terms.isEmpty ? null : glossary.revision,
      promptRevision: promptTemplate?.id,
      started: started,
    );
  }

  Future<void> _readTranslation(
    BuildContext dialog,
    BookTranslationProgress progress,
    List<BookTranslationBlock> blocks,
    ReaderOfflineSpeech Function() createSpeech,
    bool Function() allowed,
  ) {
    final token = _token;
    if (token == null) return Future.value();
    return _bookBilingualSpeech(
      token,
      _excerptChanges,
    ).readTranslation(dialog, progress, blocks, createSpeech, allowed);
  }

  Stream<BookTranslationProgress> _chapterProgress(
    BookChapterTranslation translation,
    BookChapter chapter,
    String language,
    CancellationToken request,
    bool Function() allowed,
    BookGlossarySnapshot glossary,
    BookPromptTemplate? promptTemplate,
  ) => translation
      .run(
        book: widget.book,
        chapter: chapter,
        language: language,
        token: request,
        allowed: allowed,
        canDispatch: _canDispatchReaderTask,
        glossary: glossary,
        promptTemplate: promptTemplate,
      )
      .map(
        (block) =>
            (chapter: chapter, chapterIndex: 0, chapterCount: 1, block: block),
      );

  Future<bool> _canDispatchReaderTask() =>
      canDispatchBookModelWork(widget.platform, () => _foreground);
}

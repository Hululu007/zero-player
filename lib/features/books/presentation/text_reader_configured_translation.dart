part of 'book_reader_page.dart';

extension _TextReaderConfiguredTranslation on _BookReaderPageState {
  bool get _localChapterTranslation =>
      _books.readingAssistant?.supports(BookAssistantPurpose.translation) ==
      true;

  bool get _chapterTranslationAvailable =>
      _localChapterTranslation ||
      (_bookModelSettingsAllowed && _chapterTranslationProvider != null);

  Future<ConfiguredChapterProvider?> _resolveChapterTranslationProvider(
    bool Function() current, {
    String? providerId,
  }) async {
    try {
      return await BookConfiguredChapterTranslation.resolveProvider(
        _books,
        widget.book,
        () {
          if (!current()) throw const RequestCancelled();
        },
        providerId: providerId,
      );
    } on Exception {
      return null;
    }
  }

  Future<void> _refreshChapterTranslationProvider() async {
    final generation = ++_chapterBindingGeneration;
    bool current() => mounted && generation == _chapterBindingGeneration;
    final provider = await _resolveChapterTranslationProvider(current);
    if (current() && provider != _chapterTranslationProvider) {
      _update(() => _chapterTranslationProvider = provider);
    }
  }

  Future<void> _openConfiguredTranslation(
    BookChapter chapter,
    CancellationToken token,
    bool Function() allowed,
    BookTranslationTask? previous, {
    List<BookChapter>? wholeCatalog,
    String? initialLanguage,
  }) async {
    final assistant = _books.configuredAssistant;
    final defaults = _books.modelBindings;
    final sharing = _books.modelSharingPolicy;
    if (assistant == null || defaults == null || sharing == null) return;
    _stopAutomation();
    try {
      final book = widget.book;
      if (wholeCatalog != null) {
        await BookConfiguredWholeTranslation.inspectCatalog(
          _books,
          book,
          wholeCatalog,
          token,
          allowed,
        );
      }
      final snapshot = await _books.runChapterModelWork(
        token,
        (active) =>
            BookReadingSnapshotReader(_books).read(book, chapter, active),
      );
      if (!mounted || !allowed()) return;
      if (chapter == _chapter &&
          _chapterPresentation(chapter.title, snapshot.body).text != _text) {
        throw const FormatException('显示正文已变化，请重新打开章节');
      }
      if (previous != null &&
          wholeCatalog == null &&
          previous.displayVersion != snapshot.chapter.displayVersion) {
        throw const FormatException('任务的原正文显示版本已变化');
      }
      final scope = BookConfiguredChapterTranslation(
        books: _books,
        book: book,
        chapter: chapter,
        source: snapshot,
        reader: token,
        allowed: allowed,
        defaults: defaults,
        policy: sharing(),
        assistant: assistant,
      );
      final createSpeech = _books.readerSpeech;
      await showConfiguredBookTranslation(
        context,
        scope: scope,
        sourceLength: snapshot.body.length,
        accessChanges: _excerptChanges,
        canDispatch: _canDispatchReaderTask,
        previous: previous,
        initialLanguage: initialLanguage,
        whole: wholeCatalog == null
            ? null
            : BookConfiguredWholeTranslation(scope, wholeCatalog),
        adopter: _chapterAdoption(scope),
        speech: createSpeech == null
            ? null
            : (current, changes) =>
                  (dialog, progress, blocks) =>
                      _bookBilingualSpeech(token, changes).readTranslation(
                        dialog,
                        progress,
                        blocks,
                        createSpeech,
                        current,
                      ),
      );
    } on RequestCancelled {
      return;
    } on MissingWholeTranslationChapters catch (missing) {
      if (mounted && allowed()) {
        await showMissingTranslationChapters(
          context,
          missing.chapters,
          allowed: allowed,
          changes: _excerptChanges,
        );
      }
    } on FormatException catch (error) {
      if (allowed()) _readerNotice(error.message);
    } on Exception {
      if (allowed()) _readerNotice('暂时无法准备模型翻译');
    }
  }

  AdoptConfiguredChapter? _chapterAdoption(
    BookConfiguredChapterTranslation scope,
  ) {
    if (scope.chapter != _chapter) return null;
    return (plan, task, language, blocks, active) async {
      await scope.validate(plan);
      await _adoptCurrentTranslation(
        language,
        blocks,
        active,
        task,
        checkApproval: () => scope.check(plan),
      );
    };
  }
}

part of 'book_reader_page.dart';

enum _ExcerptAction {
  locate,
  creative,
  assistant,
  question,
  shortTranslation,
  modelAuthorization,
}

typedef _TextExcerpt = ({
  BookChapter chapter,
  VersionAnchor anchor,
  int start,
  int end,
  ReadingRange visible,
  CancellationToken token,
  bool Function() current,
  Future<VersionAnchor> Function([CancellationToken?]) validateSource,
});

extension _TextReaderExcerpt on _BookReaderPageState {
  Future<void> _cleanupSelection() async {
    _stopAutomation();
    try {
      await editReadingCleanup(
        context,
        _books,
        widget.book,
        selected: _selection,
        body: _text,
      );
    } on Exception {
      if (mounted) _readerNotice('无法打开阅读净化规则');
    }
  }

  Future<void> Function(ReadingRange)? get _readSelectionAction {
    if (widget.workReading != null) return _openWorkDraft;
    if (_sourceStatus.isNotEmpty) return null;
    return widget.book.sourceId == 'local'
        ? _openImportedTextDraft
        : _openTextExcerpt;
  }

  String get _readSelectionLabel =>
      widget.workReading != null || widget.book.sourceId == 'local'
      ? '创意改写'
      : '阅读选区';

  bool get _verifiedChapterReady =>
      _ready &&
      _text.isNotEmpty &&
      widget.book.sourceId != 'local' &&
      _sourceStatus.isEmpty &&
      _marksAllowed();

  bool Function() _captureChapterAccess(
    CancellationToken token, {
    bool allowLocalBranches = false,
  }) {
    final chapter = _chapter;
    final visible = _text;
    final vault = _books.store.vault;
    final private = vault.isPrivate(widget.book.id);
    final session = private ? vault.captureSession() : null;
    return () {
      if (!mounted ||
          token.isCancelled ||
          _chapter != chapter ||
          _text != visible ||
          !(allowLocalBranches
              ? _chapterVariantsReady
              : _verifiedChapterReady) ||
          vault.isPrivate(widget.book.id) != private) {
        return false;
      }
      if (session == null) return true;
      try {
        vault.checkSession(session);
        return true;
      } on VaultLockedException {
        return false;
      }
    };
  }

  Listenable get _excerptChanges => Listenable.merge([
    _books.policy,
    _books.moduleChanges,
    _books.sourceRiskChanges,
    _books.readingCleanup,
    _books.store.vault,
  ]);

  Future<void> _openBookPromptTemplates({
    BookAssistantPurpose initialPurpose = BookAssistantPurpose.translation,
  }) async {
    final token = _token;
    if (!_aiWorkbenchAvailable || token == null) return;
    final allowed = _captureAiAccess(token);
    _stopAutomation();
    await Navigator.of(context, rootNavigator: true).push<void>(
      MaterialPageRoute(
        builder: (_) => BookPromptTemplatesPage(
          templates: BookPromptTemplates.forBook(_books.store, widget.book),
          initialPurpose: initialPurpose,
          allowed: allowed,
          textAllowed: _books.policy.textAllowed,
          accessChanges: _excerptChanges,
          assistantUsesTemplates:
              _configuredTrialAvailable(widget.workReading) ||
              _books.readingAssistant?.supportsCustomPrompts == true,
        ),
      ),
    );
  }

  bool Function()? _captureExcerptAccess(CancellationToken token) {
    final chapter = _chapter;
    final visible = _text;
    final vault = _books.store.vault;
    final private = vault.isPrivate(widget.book.id);
    if (private && !vault.unlocked) return null;
    final session = private ? vault.captureSession() : null;
    bool shelfCurrent() {
      if (private != vault.isPrivate(widget.book.id)) return false;
      if (session == null) return true;
      try {
        vault.checkSession(session);
        return true;
      } on VaultLockedException {
        return false;
      }
    }

    return () =>
        mounted &&
        !token.isCancelled &&
        _ready &&
        _chapter == chapter &&
        _text == visible &&
        _books.kindAllowed(BookKind.text) &&
        _marksAllowed() &&
        shelfCurrent();
  }

  Future<void> _openTextExcerpt(
    ReadingRange? selection, {
    _ExcerptAction? initialAction,
    bool wholeChapter = false,
    BookAiRewrite? rewrite,
  }) async {
    final token = _token;
    if (token == null || !_ready) return;
    final current = _captureExcerptAccess(token);
    if (current == null) return;
    final chapter = _chapter;
    final visible = _text;
    final access = _excerptChanges;
    _stopAutomation();
    final reader = BookReadingSnapshotReader(_books);
    try {
      if (initialAction == _ExcerptAction.creative) {
        await _prepareRewriteSource(token);
      }
      final snapshot = await reader.readLocal(widget.book, chapter, token);
      if (!current()) return;
      final rendered = _chapterPresentation(chapter.title, snapshot.body);
      if (rendered.text != visible) {
        throw const FormatException('显示正文已变化，请重新打开章节');
      }
      final range =
          selection ??
          (wholeChapter
              ? (start: rendered.bodyStart, end: visible.length)
              : _originalCreativeRange(snapshot, rendered));
      if (range.start < rendered.bodyStart ||
          range.end > visible.length ||
          range.end <= range.start) {
        throw const FormatException('请选择章节正文中的文字');
      }
      if (wholeChapter &&
          range.end - range.start > BookReadingAssistant.maxQuoteLength) {
        throw const FormatException('本章超过单次处理范围，请从当前位置开始');
      }
      final start = range.start - rendered.bodyStart + rendered.sourceStart;
      final end = range.end - rendered.bodyStart + rendered.sourceStart;
      final anchor = wholeChapter
          ? snapshot.chapterAnchor(start, end)
          : snapshot.anchor(start, end);
      Future<VersionAnchor> validateSource([CancellationToken? request]) =>
          reader.selectLocal(
            widget.book,
            chapter,
            request ?? token,
            displayVersion: anchor.displayVersion,
            start: start,
            end: end,
            wholeChapter: wholeChapter,
          );

      final action =
          initialAction ??
          await _showExcerpt(anchor, chapter.title, current, access);
      if (!mounted || action == null || !current()) return;
      final locate = await _useExcerpt(
        action,
        (
          chapter: chapter,
          anchor: anchor,
          start: start,
          end: end,
          visible: range,
          token: token,
          current: current,
          validateSource: validateSource,
        ),
        access,
        rewrite: rewrite,
      );
      if (!locate || !current()) return;
      await validateSource();
      if (!current()) return;
      _endSelectionForTurn();
      _showMatch(TextRange(start: range.start, end: range.end));
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && !token.isCancelled) _readerNotice(error.message);
    } on Exception {
      if (mounted && !token.isCancelled) _readerNotice('暂时无法读取选区');
    }
  }

  Future<bool> _useExcerpt(
    _ExcerptAction action,
    _TextExcerpt excerpt,
    Listenable access, {
    BookAiRewrite? rewrite,
  }) async {
    if (action == _ExcerptAction.locate) return true;
    if (action == _ExcerptAction.question) {
      return _openModelPreflight(
        excerpt,
        access,
        initialScene: ModelScene.question,
        fixedScene: true,
      );
    }
    if (action == _ExcerptAction.modelAuthorization) {
      return _openModelPreflight(excerpt, access);
    }
    if (action == _ExcerptAction.shortTranslation) {
      return _translateShortExcerpt(excerpt, access);
    }
    final anchor = excerpt.anchor;
    final token = excerpt.token;
    final current = excerpt.current;
    final validateSource = excerpt.validateSource;
    void check(String text) {
      if (!current() || !_books.policy.textAllowed(text)) {
        throw const ContentBlocked();
      }
    }

    if (action == _ExcerptAction.creative) {
      await _openVerifiedDraft(excerpt, access, check, rewrite: rewrite);
      return false;
    }
    final assistant = _books.readingAssistant;
    if (assistant == null) return false;
    return await showBookAssistant(
          context,
          assistant: assistant,
          quote: anchor.quote,
          allowed: current,
          accessChanges: access,
          run: (purpose, input, caller) =>
              withLinkedCancellation(token, caller, (request) async {
                final glossary = purpose == BookAssistantPurpose.translation
                    ? await BookTranslationGlossary(_books.store).load(
                        widget.book,
                        () {
                          request.check();
                          check(anchor.quote);
                        },
                      )
                    : BookGlossarySnapshot.empty;
                return assistant.run(
                  store: _books.store,
                  book: widget.book,
                  selection: anchor,
                  purpose: purpose,
                  input: input,
                  token: request,
                  check: check,
                  validateSource: () => validateSource(request),
                  glossary: glossary.forText(input, anchor.quote),
                  promptTemplate: await assistant.activeTemplate(
                    _books.store,
                    widget.book,
                    purpose,
                    () => check(anchor.quote),
                  ),
                );
              }),
        ) ==
        true;
  }

  Future<void> _openImportedTextDraft(ReadingRange range) async {
    final token = _token;
    if (token == null || !_ready || !_marksAllowed()) return;
    final chapter = _chapter;
    final expected = _text;
    final book = widget.book;
    final vault = _books.store.vault;
    final private = vault.isPrivate(book.id);
    final session = private ? vault.captureSession() : null;
    void check(String text) {
      token.check();
      if (!mounted ||
          !_marksAllowed() ||
          _chapter != chapter ||
          _text != expected ||
          vault.isPrivate(book.id) != private ||
          !_books.policy.textAllowed(text)) {
        throw const ContentBlocked();
      }
      if (session != null) vault.checkSession(session);
    }

    try {
      if (range.start < chapter.title.length + 2 ||
          range.end > expected.length) {
        throw const FormatException('请选择章节正文中的文字');
      }
      final source = VersionChapter(
        baseId: book.id,
        chapterId: chapter.id,
        revision: versionTextDigest(expected),
        displayPolicyVersion: versionTextDigest(expected),
        paragraphs: [VersionParagraph(chapter.id, expected)],
      );
      final anchor = source.anchor(chapter.id, range.start, range.end);
      _stopAutomation();
      await showBookCreativeDraft(
        context,
        BookCreativeDrafts(
          store: _books.store,
          book: book,
          selection: anchor,
          check: check,
          validateSource: () async {
            final body = await _books.readText(
              book,
              chapter,
              token,
              offlineOnly: widget.offlineOnly,
            );
            check(anchor.quote);
            if (_chapterPresentation(
                  chapter.title,
                  _cleanText(book, chapter, body),
                ).text !=
                expected) {
              throw const FormatException('显示正文已变化，请重新选择');
            }
          },
        ),
        location: chapter.title,
        accessChanges: _excerptChanges,
        confirmCopy: true,
        adopt: !supportsLocalTextBranches(book) || widget.workReading != null
            ? null
            : (dialog, draft) => _adoptImportedTextDraft(
                dialog,
                chapter,
                expected,
                range,
                draft,
                token,
              ),
        exportDraft: (dialog, text) => _exportImportedTextEdition(
          dialog,
          chapter: chapter,
          displayed: expected,
          range: range,
          draft: text,
          token: token,
          check: check,
        ),
      );
    } on FormatException catch (error) {
      if (mounted && !token.isCancelled) _readerNotice(error.message);
    } on Exception {
      if (mounted && !token.isCancelled) _readerNotice('创意副本暂不可用');
    }
  }

  Future<bool> _translateShortExcerpt(
    _TextExcerpt excerpt,
    Listenable access,
  ) async {
    final policy = _books.modelSharingPolicy?.call();
    if (policy == null || !excerpt.current()) return false;
    final other = await showBookMyMemoryDialog(
      context,
      BookMyMemoryTranslation(
        books: _books,
        book: widget.book,
        selection: excerpt.anchor,
        policy: policy,
        accessChanges: access,
        current: excerpt.current,
        validateSource: excerpt.validateSource,
      ),
      excerpt.token,
    );
    if (!other || !mounted || !excerpt.current()) return false;
    return _openModelPreflight(
      excerpt,
      access,
      initialScene: ModelScene.onlineTranslation,
      fixedScene: true,
    );
  }

  Future<_ExcerptAction?> _showExcerpt(
    VersionAnchor anchor,
    String chapter,
    bool Function() current,
    Listenable access,
  ) => showDialog<_ExcerptAction>(
    context: context,
    builder: (context) => ListenableBuilder(
      listenable: access,
      builder: (context, _) {
        if (!current()) {
          final route = ModalRoute.of(context);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (route != null && route.isActive) {
              route.navigator?.removeRoute(route);
            }
          });
          return const SizedBox.shrink();
        }
        return AlertDialog(
          title: const Text('阅读选区'),
          scrollable: true,
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [Text(chapter), SelectableText(anchor.quote)],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('关闭'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, _ExcerptAction.locate),
              child: const Text('定位原文'),
            ),
            if (anchor.quote.length <= BookCreativeDrafts.maxTextLength)
              TextButton(
                onPressed: () =>
                    Navigator.pop(context, _ExcerptAction.creative),
                child: const Text('创意改写'),
              ),
            if (_books.readingAssistant?.excerptPurposes.isNotEmpty == true &&
                anchor.quote.length <= BookCreativeDrafts.maxTextLength)
              TextButton(
                onPressed: () =>
                    Navigator.pop(context, _ExcerptAction.assistant),
                child: const Text('阅读助手'),
              ),
            if (_books.modelSharingPolicy != null &&
                !_books.store.vault.isPrivate(widget.book.id) &&
                BookMyMemoryRequest.supportsSelection(anchor.quote))
              TextButton(
                onPressed: () =>
                    Navigator.pop(context, _ExcerptAction.shortTranslation),
                child: const Text('短选区翻译'),
              ),
            if (_books.modelBindings != null &&
                _books.modelSharingPolicy != null)
              TextButton(
                onPressed: () =>
                    Navigator.pop(context, _ExcerptAction.modelAuthorization),
                child: const Text('检查模型授权'),
              ),
          ],
        );
      },
    ),
  );
}

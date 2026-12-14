part of 'book_reader_page.dart';

typedef _QuestionChapterText = ({
  String body,
  VersionAnchor Function(int, int) anchor,
});

extension _ReaderQuestionChapters on _BookReaderPageState {
  Future<void> _chooseReaderQuestionChapters(
    CancellationToken token,
    bool Function() allowed,
  ) async {
    if (!_configuredTrialAvailable(widget.workReading)) return;
    try {
      final catalog = _chapters;
      final numbers = await _offlineQuestionNumbers(
        catalog,
        catalog.length,
        token,
      );
      if (!mounted || !allowed()) return;
      final candidates = <int, String>{
        for (final number in numbers) number: catalog[number - 1].title,
      };
      if (candidates.length < 2) {
        _readerNotice('请先下载至少两个有来源记录的章节');
        return;
      }
      final selected = await chooseBookQuestionChapters(
        context,
        chapters: candidates,
        current: _index + 1,
        allowed: allowed,
        changes: _excerptChanges,
      );
      if (selected == null || !allowed()) return;
      final sources = <BookQuestionSource>[
        for (final number in selected)
          await _prepareQuestionSource(catalog[number - 1], number, token),
      ];
      if (!allowed()) return;
      await _openCrossChapterQuestion(BookQuestionScope(sources));
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (allowed()) _readerNotice(error.message);
    } on Exception {
      if (allowed()) _readerNotice('所选章节暂不能用于跨章问答');
    }
  }

  Future<List<int>> _offlineQuestionNumbers(
    List<BookChapter> catalog,
    int through,
    CancellationToken token,
  ) async {
    final work = widget.workReading;
    final proofs = work == null
        ? await _books.store.provenChapters('text', widget.book)
        : null;
    token.check();
    bool eligible(BookChapter chapter) =>
        (work?.canOpen(chapter) ?? proofs!.contains(chapter.id)) &&
        _books.policy.textAllowed(chapter.title);
    return [
      for (var index = 0; index < through; index++)
        if (eligible(catalog[index])) index + 1,
    ];
  }

  Future<void> _searchReaderQuestionChapters(
    CancellationToken token,
    bool Function() allowed,
  ) async {
    final catalog = _chapters;
    final work = widget.workReading;
    final lease = _books.downloadGuard.lease();
    final display = _books.chapterPolicy.displayRevision;
    final cleanup = _books.readingCleanup.revision;
    bool current() =>
        allowed() &&
        identical(catalog, _chapters) &&
        _configuredTrialAvailable(work) &&
        lease == _books.downloadGuard.lease() &&
        display == _books.chapterPolicy.displayRevision &&
        cleanup == _books.readingCleanup.revision;
    if (catalog.isEmpty || !current()) return;
    final scope = await chooseBookQuestionSearch(
      context,
      chapterCount: catalog.length,
      allowed: current,
      changes: _excerptChanges,
      scan: (search, through, caller, progress) =>
          withLinkedCancellation(token, caller, (active) async {
            void checkRunning() {
              active.check();
              if (!mounted || !_foreground || !identical(catalog, _chapters)) {
                throw const RequestCancelled();
              }
            }

            void check() {
              checkRunning();
              if (!current()) throw const RequestCancelled();
            }

            check();
            final numbers = await _offlineQuestionNumbers(
              catalog,
              through,
              active,
            );
            check();
            return _scanQuestionCorpus(
              search,
              catalog,
              numbers,
              active,
              check,
              checkRunning,
              progress,
            );
          }),
    );
    if (scope == null || !current()) return;
    await _openCrossChapterQuestion(scope);
  }

  Future<BookQuestionSearchResult> _scanQuestionCorpus(
    BookQuestionSearch search,
    List<BookChapter> catalog,
    List<int> numbers,
    CancellationToken active,
    void Function() check,
    void Function() checkRunning,
    void Function(int, int) progress,
  ) {
    final work = widget.workReading;
    final reader = BookReadingSnapshotReader(_books);
    return search.scanBatches(
      numbers,
      (batch, visit) async {
        check();
        final chapters = [for (final number in batch) catalog[number - 1]];
        void add(int index, _QuestionChapterText? text) {
          visit(batch[index], _questionSearchDocument(chapters[index], text));
        }

        if (work == null) {
          await reader.visitPublicBatch(
            widget.book,
            chapters,
            active,
            checkRunning,
            (index, snapshot) {
              add(
                index,
                snapshot == null
                    ? null
                    : (body: snapshot.body, anchor: snapshot.chapterAnchor),
              );
            },
          );
        } else {
          await work.visitPublicSearchBatch(
            chapters,
            active,
            checkRunning,
            (index, body) => add(
              index,
              body == null
                  ? null
                  : _workQuestionText(work, chapters[index], body),
            ),
          );
        }
        check();
      },
      active,
      progress,
      batchSize: BookReadingSnapshotBatch.chapterLimit,
    );
  }

  _QuestionChapterText _workQuestionText(
    BookWorkReading work,
    BookChapter chapter,
    String body,
  ) {
    final display = work.displayChapter(chapter, body);
    return (
      body: body,
      anchor: (start, end) => display.anchor(chapter.id, start, end),
    );
  }

  BookQuestionSearchDocument? _questionSearchDocument(
    BookChapter chapter,
    _QuestionChapterText? text,
  ) {
    if (text == null) return null;
    try {
      return (
        title: chapter.title,
        body: text.body,
        visibleFrom: _questionDisplayStart(chapter, text.body),
        anchor: text.anchor,
      );
    } on FormatException {
      return null;
    }
  }

  Future<BookQuestionSource> _prepareQuestionSource(
    BookChapter chapter,
    int number,
    CancellationToken token,
  ) async {
    final text = await _readQuestionChapter(chapter, token);
    final start = _questionDisplayStart(chapter, text.body);
    var end = math.min(
      start + BookQuestionScope.maxChapterLength,
      text.body.length,
    );
    if (!versionTextBoundary(text.body, end)) end--;
    if (end <= start || text.body.substring(start, end).trim().isEmpty) {
      throw FormatException('第 $number 章没有可用于问答的正文');
    }
    return (
      number: number,
      title: chapter.title,
      anchor: text.anchor(start, end),
      excerpt: end != text.body.length,
    );
  }

  int _questionDisplayStart(BookChapter chapter, String body) {
    final shown = _chapterPresentation(chapter.title, body);
    if (chapter.id == _chapter.id && shown.text != _text) {
      throw const FormatException('当前章的显示版本已变化，请重新打开');
    }
    return shown.sourceStart;
  }

  Future<_QuestionChapterText> _readQuestionChapter(
    BookChapter chapter,
    CancellationToken token,
  ) async {
    if (!_configuredTrialAvailable(widget.workReading)) {
      throw const ContentBlocked();
    }
    if (widget.workReading case final work?) {
      final body = (await work.read(chapter, token)).body;
      return _workQuestionText(work, chapter, body);
    }
    final snapshot = await BookReadingSnapshotReader(
      _books,
    ).read(widget.book, chapter, token);
    return (body: snapshot.body, anchor: snapshot.chapterAnchor);
  }

  BookChapter _chapterForQuestionSource(BookQuestionSource source) {
    final chapter = _chapters.elementAtOrNull(source.number - 1);
    if (chapter == null ||
        chapter.id != source.anchor.chapterId ||
        chapter.title != source.title) {
      throw const FormatException('目录或章名已变化，请重新选择问答范围');
    }
    return chapter;
  }

  Future<void> _openCrossChapterQuestion(
    BookQuestionScope scope, {
    BookQuestionThread? thread,
  }) async {
    final token = _token;
    final defaults = _books.modelBindings;
    final policy = _books.modelSharingPolicy?.call();
    final assistant = _books.configuredAssistant;
    if (token == null ||
        defaults == null ||
        policy == null ||
        assistant == null ||
        !_aiWorkbenchAvailable ||
        !_configuredTrialAvailable(widget.workReading)) {
      return;
    }
    final captured = _captureAiAccess(token);
    final lifetime = CancellationToken();
    bool allowed() =>
        !lifetime.isCancelled &&
        captured() &&
        _configuredTrialAvailable(widget.workReading);
    void requireScope() {
      if (!allowed()) throw const RequestCancelled();
    }

    void check(String text) {
      requireScope();
      if (!_books.policy.textAllowed(text)) throw const ContentBlocked();
    }

    final authorization = BookModelAuthorization.question(
      defaults: defaults,
      policy: policy,
      store: _books.store,
      book: widget.book,
      scope: scope,
      checkScope: requireScope,
      validateSource: (source) =>
          withLinkedCancellation(lifetime, token, (active) async {
            final chapter = _chapterForQuestionSource(source);
            final text = await _readQuestionChapter(chapter, active);
            return text.anchor(source.anchor.start, source.anchor.end);
          }),
    );
    try {
      scope.checkText(check);
      _stopAutomation();
      final changes = _excerptChanges;
      final edition = widget.workReading?.label ?? '原作';
      final retrieval = scope.retrievalLabel;
      final plan = await _chooseReaderModel(
        authorization,
        changes,
        allowed,
        chapter: [
          edition,
          ?retrieval,
          '已选 ${scope.sources.length} 章',
        ].join(' · '),
        selectionLength: scope.textLength,
        selectionLabel: '所选离线章节的正文片段',
        initialScene: ModelScene.question,
        fixedScene: true,
        returningToQuestion: thread != null,
      );
      if (plan == null || !mounted || !allowed()) return;
      final request = assistant.open(
        authorization,
        plan,
        check,
        questionHistory: const [],
      );
      final conversation = thread ?? BookQuestionThread();
      final citation = await showBookConfiguredQuestion(
        context,
        request,
        changes,
        chapter: edition,
        thread: conversation,
        canDispatch: _canDispatchReaderTask,
      );
      if (citation == null || !allowed()) return;
      await _openCrossChapterCitation(request, citation, conversation, token);
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && _ready) _readerNotice(error.message);
    } on Exception {
      if (mounted && _ready) _readerNotice('跨章问答的原文范围已不可用');
    } finally {
      lifetime.cancel();
    }
  }

  Future<void> _openCrossChapterCitation(
    BookConfiguredSelection request,
    VersionAnchor citation,
    BookQuestionThread thread,
    CancellationToken token,
  ) async {
    final scope = request.questionScope!;
    final chapter = _chapterForQuestionSource(
      scope.sourceForCitation(citation),
    );
    await request.revalidate();
    final text = await _readQuestionChapter(chapter, token);
    request.check();
    citation.rangeOf(text.anchor(citation.start, citation.end));
    final shown = _chapterPresentation(chapter.title, text.body);
    final start = citation.start - shown.sourceStart + shown.bodyStart;
    final end = citation.end - shown.sourceStart + shown.bodyStart;
    if (start < shown.bodyStart || end > shown.text.length) {
      throw const FormatException('该引文已无法在当前版本中高亮');
    }
    var opened = token;
    if (_chapter.id != chapter.id) {
      final opening = _open(
        chapter,
        location: readerProgress(0, offset: start),
        savedTextOnly: true,
      );
      opened = _token!;
      await opening;
    }
    if (!mounted ||
        opened.isCancelled ||
        !identical(_token, opened) ||
        !_aiWorkbenchAvailable ||
        _chapter.id != chapter.id ||
        request.authorization.policy.revision != request.plan.revision) {
      return;
    }
    if (shown.text != _text) throw const FormatException('出处显示版本已变化');
    _highlightQuestionCitation(TextRange(start: start, end: end), () {
      if (!opened.isCancelled &&
          identical(_token, opened) &&
          request.authorization.policy.revision == request.plan.revision) {
        unawaited(_openCrossChapterQuestion(scope, thread: thread));
      }
    });
  }
}

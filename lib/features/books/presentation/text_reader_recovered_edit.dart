part of 'book_reader_page.dart';

extension _TextReaderRecoveredEdit on _BookReaderPageState {
  Future<void> _openWorkDraft(
    ReadingRange? range, {
    BookAiRewrite? rewrite,
  }) async {
    final reading = widget.workReading;
    final token = _token;
    if (reading == null || token == null || !_ready || !_marksAllowed()) {
      return;
    }
    final chapter = _chapter;
    final visible = _text;
    final check = _captureWorkEdit(chapter, visible, token);

    bool allowed() {
      try {
        check(visible);
        return true;
      } on Exception {
        return false;
      }
    }

    try {
      final pinned = (await reading.read(chapter, token)).body;
      check(pinned);
      final selection = range ?? _aiWorkRange(pinned, rewrite!.wholeChapter);
      final anchor = _workDraftAnchor(
        reading,
        chapter,
        pinned,
        visible,
        selection,
      );
      Future<void> verifyDisplay([CancellationToken? request]) async {
        final latest = (await reading.read(chapter, request ?? token)).body;
        check(latest);
        if (latest != pinned) throw const FormatException('可见正文已变化，请重新选择');
      }

      final source = (
        work: reading,
        chapter: chapter,
        anchor: anchor,
        check: check,
        verifyDisplay: verifyDisplay,
        token: token,
      );
      _stopAutomation();
      if (!mounted) return;
      final adopted = await _showPinnedWorkDraft(
        source,
        pinned,
        allowed,
        rewrite,
      );
      if (adopted case final edition? when mounted && allowed()) {
        _endSelectionForTurn();
        await _openAdoptedWorkDraft(
          chapter,
          edition,
          token,
          allowed,
          offset: selection.start,
          rewrite: rewrite,
        );
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && allowed()) _readerNotice(error.message);
    } on Exception {
      if (mounted && allowed()) _readerNotice('此版本暂时无法试写');
    }
  }

  Future<BookWorkBranch?> _showPinnedWorkDraft(
    _WorkDraftSource source,
    String pinned,
    bool Function() allowed,
    BookAiRewrite? rewrite,
  ) async {
    final reading = source.work!;
    final live = reading.live;
    final recovered = reading.recovered;
    BookWorkBranch? adopted;
    await showBookCreativeDraft(
      context,
      BookCreativeDrafts(
        store: _books.store,
        book: widget.book,
        selection: source.anchor,
        check: source.check,
        validateSource: source.verifyDisplay,
      ),
      location: '${reading.label} · ${source.chapter.title}',
      accessChanges: _excerptChanges,
      confirmCopy: recovered != null || widget.book.sourceId == 'local',
      scopedTrial: (dialog, caller, guard, input) => _runScopedWorkTrial(
        dialog,
        source,
        caller,
        guard,
        rewrite: rewrite,
        input: input,
      ),
      initialInstruction: rewrite?.instruction,
      closeOnAdoption: live != null,
      adoptionMessage: '已将改写采用到恢复分支',
      adopt: (dialog, draft) async {
        if (live != null) {
          adopted = await _adoptWorkDraft(dialog, source, live, draft, allowed);
          return adopted != null;
        }
        return _adoptRecoveredWorkDraft(
          dialog,
          source,
          recovered!,
          pinned,
          draft,
          allowed,
        );
      },
    );
    return adopted;
  }

  VersionAnchor _workDraftAnchor(
    BookWorkReading reading,
    BookChapter chapter,
    String pinned,
    String visible,
    ReadingRange range,
  ) {
    final shown = _chapterPresentation(chapter.title, pinned);
    if (shown.text != visible ||
        range.start < shown.bodyStart ||
        range.end > shown.text.length) {
      throw const FormatException('请选择当前版本的章节正文');
    }
    final offset = shown.sourceStart - shown.bodyStart;
    final source = workDraftChapter(
      widget.book.id,
      chapter.id,
      reading.scope,
      pinned,
    );
    return source.anchor(chapter.id, range.start + offset, range.end + offset);
  }

  Future<BookWorkBranch?> _adoptWorkDraft(
    BuildContext dialog,
    _WorkDraftSource source,
    LiveWorkEdition? edition,
    String draft,
    bool Function() allowed,
  ) async {
    final route = ModalRoute.of(dialog);
    bool active() => route?.isActive == true && dialog.mounted && allowed();
    await source.verifyDisplay();
    if (!dialog.mounted || !active()) return null;
    _configureAfterAdoption = false;
    return confirmBookWorkDraft(
      dialog,
      configureReading:
          _readAlong == null && _canConfigureReadAlong(source.work)
          ? () => _configureAfterAdoption = true
          : null,
      variants: BookChapterVariants(
        _books,
        widget.book,
        source.chapter,
        stillAllowed: active,
        readingProof: source.work?.readingProof(source.chapter),
      ),
      edition: edition,
      anchor: source.anchor,
      draft: draft,
      token: source.token,
      allowed: active,
      accessChanges: _excerptChanges,
    );
  }

  Future<void> _openAdoptedWorkDraft(
    BookChapter chapter,
    BookWorkBranch branch,
    CancellationToken token,
    bool Function() allowed, {
    required int offset,
    BookAiRewrite? rewrite,
    int? continueAiWritingThrough,
    bool replaceReading = false,
  }) async {
    final configure = _configureAfterAdoption;
    _configureAfterAdoption = false;
    final variants = BookChapterVariants(
      _books,
      widget.book,
      chapter,
      stillAllowed: allowed,
    );
    final id = branch.head!;
    final edition = await variants.workEdition(branch.id, id, token);
    if (!mounted || !allowed()) return;
    final reading = BookWorkReading.fromWork(
      variants: variants,
      branch: branch,
      revision: (
        id: id,
        number: branch.count,
        chapterId: chapter.id,
        restoredFrom: null,
      ),
      edition: edition,
    );
    if (!replaceReading &&
        rewrite == null &&
        continueAiWritingThrough == null) {
      await _readWorkEdition(
        context,
        reading,
        offset: offset,
        configureReadAlong: configure,
      );
      return;
    }
    final nextIndex = reading.chapterNumber(chapter);
    final next =
        rewrite?.continueToNext == true &&
            nextIndex > 0 &&
            nextIndex < reading.chapters.length &&
            (reading.canOpen(reading.chapters[nextIndex]) ||
                reading.canSupplement(reading.chapters[nextIndex]))
        ? reading.chapters[nextIndex]
        : null;
    if (rewrite?.continueToNext == true && next == null) {
      _readerNotice('已采用到此分支。下一章目前没有可用的离线正文');
    }
    await openBookWorkReader(
      context,
      reading,
      preferred: next ?? chapter,
      offset: next == null ? offset : 0,
      platform: widget.platform,
      replace: true,
      offlineChapterIds: widget.offlineChapterIds,
      readAlong: _readAlong?.branch == branch.id ? _readAlong : null,
      cacheAsRead:
          _cacheAsRead && widget.workReading?.live?.branch == branch.id,
      configureReadAlong: configure,
      continueAiRewrite: next != null,
      continueAiWritingThrough: continueAiWritingThrough,
    );
  }

  Future<bool> _adoptRecoveredWorkDraft(
    BuildContext dialog,
    _WorkDraftSource source,
    RecoveredWorkEdition recovered,
    String pinned,
    String draft,
    bool Function() allowed,
  ) async {
    final target = await _recoveredAdoptionTarget(dialog, recovered, allowed);
    if (target == null) return false;
    final anchor = source.anchor;
    await _books.localBooks.adoptArchivedChapter(
      book: widget.book,
      source: recovered.branch,
      version: recovered.version,
      chapterId: source.chapter.uri.fragment,
      forkName: target.forkName,
      original: pinned,
      modified: pinned.replaceRange(anchor.start, anchor.end, draft),
      active: () => source.check(anchor.quote),
      verifyDisplay: source.verifyDisplay,
    );
    return true;
  }

  Future<({String? forkName})?> _recoveredAdoptionTarget(
    BuildContext dialog,
    RecoveredWorkEdition recovered,
    bool Function() allowed,
  ) async {
    final branch = recovered.branch;
    final latest =
        !branch.archived && recovered.version == branch.history.length;
    final current = latest
        ? await chooseRecoveredAdoption(dialog, allowed, _excerptChanges)
        : false;
    if (!dialog.mounted || current == null || !allowed()) return null;
    if (current) return (forkName: null);
    final name = await chooseBookWorkBranchName(
      dialog,
      '另存恢复分支',
      allowed,
      _excerptChanges,
    );
    if (!dialog.mounted || name == null || !allowed()) return null;
    return (forkName: name);
  }

  void Function(String) _captureWorkEdit(
    BookChapter chapter,
    String visible,
    CancellationToken token,
  ) {
    final lease = _books.downloadGuard.lease();
    final display = _books.chapterPolicy.displayRevision;
    final cleanup = _books.readingCleanup.revision;
    final vault = _books.store.vault;
    final private = vault.isPrivate(widget.book.id);
    final session = private ? vault.captureSession() : null;
    return (text) {
      token.check();
      if (!mounted ||
          _chapter != chapter ||
          _text != visible ||
          !_marksAllowed() ||
          lease != _books.downloadGuard.lease() ||
          display != _books.chapterPolicy.displayRevision ||
          cleanup != _books.readingCleanup.revision ||
          private != vault.isPrivate(widget.book.id) ||
          !_books.policy.textAllowed(text)) {
        throw const ContentBlocked();
      }
      if (session != null) vault.checkSession(session);
    };
  }
}

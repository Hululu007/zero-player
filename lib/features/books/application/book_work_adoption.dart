part of 'book_chapter_variants.dart';

typedef BookWorkDraftReview = ({
  String original,
  String current,
  String draft,
  int start,
  int end,
  bool canAdoptCurrent,
  bool hasStory,
  BookWorkDraftFacts facts,
});

typedef _WorkDraftEdition = ({
  _WorkChange revision,
  List<BookChapter> catalog,
  Map<String, String>? proofs,
  Map<String, _WorkChange> changes,
});

typedef _WorkDraftChapter = ({
  _WorkChange? parent,
  String original,
  String body,
  String? proof,
  String? display,
});

VersionChapter workDraftChapter(
  String bookId,
  String chapterId,
  String scope,
  String body,
) => VersionChapter(
  baseId: bookId,
  chapterId: chapterId,
  revision: scope,
  displayPolicyVersion: versionTextDigest(body),
  paragraphs: [VersionParagraph(chapterId, body)],
);

extension BookWorkAdoption on BookChapterVariants {
  Future<BookWorkDraftReview> reviewOriginalWorkDraft({
    required VersionAnchor anchor,
    required String draft,
    required CancellationToken token,
  }) => _withBranchAccess(token, (require) async {
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).readLocal(book, chapter, token);
    final (:start, :end) = snapshot.locate(anchor);
    require();
    return (
      original: snapshot.body,
      current: snapshot.body,
      draft: _applyWorkDraft(snapshot.body, start, end, anchor.quote, draft),
      start: start,
      end: end,
      canAdoptCurrent: false,
      hasStory: false,
      facts: await _reviewDraftFacts(await _currentWorkCatalog(), null, token),
    );
  }, readOnly: true);

  Future<BookWorkBranch> adoptOriginalWorkDraft({
    required VersionAnchor anchor,
    required String draft,
    required String name,
    required CancellationToken token,
    BookWorkDraftFactChanges facts = const BookWorkDraftFactChanges(),
  }) => _commitDraft(token, (require) async {
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).readLocal(book, chapter, token);
    final (:start, :end) = snapshot.locate(anchor);
    _validateWorkDraft(anchor.quote, draft);
    final label = bookLabel(name, 81);
    final check = _checkWorkLabel(label, require);
    check();
    final index = await _workIndex();
    final id = _newWorkId(index, label);
    final catalog = await _pinCatalog(null, check);
    final chapterBranch = await adopt(
      anchor: anchor,
      start: start,
      end: end,
      name: label,
      text: draft,
      token: token,
    );
    final revision = chapterBranch.revisions.single;
    final story = facts.isEmpty
        ? null
        : await _adoptDraftFacts(
            previous: null,
            catalog: (await _readWorkCatalog(catalog))!.chapters,
            changes: facts,
            evidence: (
              branch: chapterBranch.id,
              revision: revision,
              start: start,
              draft: draft,
            ),
            token: token,
            require: check,
          );
    return _commitWorkChange(index, id, label, (
      parent: null,
      number: 1,
      chapter: chapter.id,
      branch: chapterBranch.id,
      revision: revision,
      story: story,
      catalog: catalog,
      restoredFrom: null,
      baseOnly: false,
      stage: null,
    ), check);
  });

  Future<BookWorkDraftReview> reviewWorkDraft({
    required String branchId,
    required String edition,
    required VersionAnchor anchor,
    required String draft,
    required CancellationToken token,
  }) => _withBranchAccess(token, (require) async {
    final index = await _workIndex();
    final branch = _requireWorkBranch(index, branchId);
    final pinned = await _loadWorkDraftEdition(index, branch, edition, require);
    final source = await _loadWorkDraftChapter(
      pinned,
      token,
      require,
      _readingFingerprint(branch, edition, chapter.id),
    );
    final updated = _replaceWorkSelection(
      branchId,
      edition,
      source.body,
      anchor,
      draft,
    );
    return (
      original: source.original,
      current: source.body,
      draft: updated,
      start: anchor.start,
      end: anchor.end,
      canAdoptCurrent:
          branch.head == edition && branch.state == BookWorkBranchState.active,
      hasStory: source.parent?.story != null,
      facts: await _reviewDraftFacts(pinned.catalog, source.parent, token),
    );
  }, readOnly: true);

  Future<BookWorkBranch> adoptWorkDraft({
    required String branchId,
    required String edition,
    required VersionAnchor anchor,
    required String draft,
    required CancellationToken token,
    String? forkName,
    BookWorkDraftFactChanges facts = const BookWorkDraftFactChanges(),
  }) => _commitDraft(token, (require) async {
    final index = await _workIndex();
    final branch = _requireWorkBranch(index, branchId);
    if (forkName == null &&
        (branch.head != edition ||
            branch.state != BookWorkBranchState.active)) {
      throw const FormatException('分支已更新。可重新核对，或从此版本另存分支。');
    }
    final pinned = await _loadWorkDraftEdition(index, branch, edition, require);
    return _writeWorkDraft(
      index,
      branch,
      pinned,
      parent: (id: edition, number: pinned.revision.number),
      anchor: anchor,
      draft: draft,
      token: token,
      require: require,
      forkName: forkName,
      facts: facts,
    );
  });

  Future<BookWorkBranch> _writeWorkDraft(
    Map<String, BookWorkBranch> index,
    BookWorkBranch branch,
    _WorkDraftEdition pinned, {
    required ({String id, int number}) parent,
    required VersionAnchor anchor,
    required String draft,
    required CancellationToken token,
    required void Function() require,
    required BookWorkDraftFactChanges facts,
    String? forkName,
    String? stageSummary,
    _WorkStageAdoption? stage,
  }) async {
    final source = await _loadWorkDraftChapter(
      pinned,
      token,
      require,
      _readingFingerprint(branch, parent.id, chapter.id),
    );
    _replaceWorkSelection(branch.id, parent.id, source.body, anchor, draft);
    final summary = stageSummary == null
        ? null
        : BookWorkStageDraft.readSummary(stageSummary);
    if (summary != null &&
        (anchor.start != 0 || anchor.end != source.body.length)) {
      throw const FormatException('阶段章摘要须绑定整章采用稿');
    }
    if (parent.number >= BookWorkBranches._historyLimit) {
      throw const FormatException('全书分支的版本已达到数量上限');
    }
    final label = forkName == null ? branch.name : bookLabel(forkName, 81);
    final checkLabel = _checkWorkLabel(label, require);
    void check() {
      checkLabel();
      if (summary != null) {
        if (!books.policy.textAllowed(summary)) throw const ContentBlocked();
        _checkBookText(summary);
      }
      if (stage?.review case final review?) {
        _checkWorkStageText(chapter, review);
      }
    }

    check();
    final target = _draftTarget(
      index,
      branch,
      parent.id,
      parent.number,
      label,
      forkName != null,
    );
    final chapterBranch =
        source.parent?.branch ??
        versionTextDigest(jsonEncode([branch.id, chapter.id, 'workPatch']));
    final replacement = versionTextDigest(draft);
    await _storeVariantText(replacement, draft);
    final revision = await _writeWorkTextPatch((
      branch: chapterBranch,
      parent: source.parent?.revision,
      proof: source.proof,
      display: source.display,
      start: anchor.start,
      end: anchor.end,
      replacement: replacement,
      stageSummary: summary,
    ));
    final checkpoint = _stageForWorkChange(stage, revision);
    final story = await _adoptDraftFacts(
      previous: source.parent,
      catalog: pinned.catalog,
      changes: facts,
      evidence: (
        branch: chapterBranch,
        revision: revision,
        start: anchor.start,
        draft: draft,
      ),
      token: token,
      require: check,
    );
    // Unchanged pins retain their evidence revisions for dependency review.
    return _commitWorkChange(index, target, label, (
      parent: parent.id,
      number: parent.number + 1,
      chapter: chapter.id,
      branch: chapterBranch,
      revision: revision,
      story: story,
      catalog: await _catalogAfterEdit(
        pinned.revision.catalog,
        pinned.catalog,
        pinned.proofs,
        source.proof,
        check,
      ),
      restoredFrom: null,
      baseOnly: false,
      stage: checkpoint,
    ), check);
  }

  Future<BookWorkBranch> _commitDraft(
    CancellationToken token,
    Future<BookWorkBranch> Function(void Function()) save,
  ) => _withBranchAccess(token, save).onError((Object error, StackTrace stack) {
    if (isSqliteDiskFull(error)) {
      throw const FormatException('磁盘空间不足，试写未采用。请腾出空间后重试。');
    }
    Error.throwWithStackTrace(error, stack);
  });

  String _draftTarget(
    Map<String, BookWorkBranch> index,
    BookWorkBranch source,
    String edition,
    int number,
    String label,
    bool fork,
  ) {
    if (!fork) return source.id;
    final id = _newWorkId(index, label);
    index[id] = (
      id: id,
      name: label,
      head: edition,
      count: number,
      fork: (branch: source.id, revision: edition, number: number),
      state: BookWorkBranchState.active,
    );
    return id;
  }

  Future<_WorkDraftEdition> _loadWorkDraftEdition(
    Map<String, BookWorkBranch> index,
    BookWorkBranch branch,
    String edition,
    void Function() require, {
    List<BookWorkStageCheckpointRef>? checkpoints,
  }) async {
    final selected = await _workChange(index, branch, edition);
    final base = await _readWorkCatalog(selected.catalog);
    final catalog = base?.chapters ?? await _currentWorkCatalog();
    return (
      revision: selected,
      catalog: catalog,
      proofs: base?.proofs,
      changes: await _workSelections(
        index,
        branch,
        edition,
        require,
        checkpoints: checkpoints,
      ),
    );
  }

  Future<_WorkDraftChapter> _loadWorkDraftChapter(
    _WorkDraftEdition pinned,
    CancellationToken token,
    void Function() require,
    String? supplementalProof,
  ) async {
    if (!pinned.catalog.any((item) => item.id == chapter.id)) {
      throw const FormatException('所选版本的目录缺少此章');
    }
    if (pinned.changes[chapter.id] case final parent?) {
      final text = await _readRevision(
        require,
        parent.branch,
        parent.revision,
        token,
      );
      return (
        parent: parent,
        original: text.original,
        body: text.modified,
        proof: null,
        display: null,
      );
    }
    final proof = pinned.proofs?[chapter.id] ?? supplementalProof;
    if (proof == null) throw const FormatException('此版本缺少本章底本');
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).readBranch(book, chapter, token, fingerprint: proof);
    return (
      parent: null,
      original: snapshot.body,
      body: snapshot.body,
      proof: snapshot.proofFingerprint,
      display: snapshot.chapter.displayVersion,
    );
  }

  String _replaceWorkSelection(
    String branch,
    String edition,
    String body,
    VersionAnchor anchor,
    String draft,
  ) {
    final source = workDraftChapter(
      book.id,
      chapter.id,
      liveWorkReadingScope(branch, edition),
      body,
    );
    if (!source.resolves(anchor)) {
      throw const FormatException('试写选区已变化，请重新选择');
    }
    return _applyWorkDraft(body, anchor.start, anchor.end, anchor.quote, draft);
  }

  String _applyWorkDraft(
    String body,
    int start,
    int end,
    String quote,
    String draft,
  ) {
    _validateWorkDraft(quote, draft);
    final modified = body.replaceRange(start, end, draft);
    _checkBookText(modified);
    return modified;
  }

  void _validateWorkDraft(String quote, String draft) {
    if (draft.trim().isEmpty ||
        draft.length > BookChapterVariants.maxReplacementLength ||
        utf8.decode(utf8.encode(draft)) != draft) {
      throw const FormatException('请输入有效的试写内容');
    }
    if (draft == quote) throw const FormatException('请先修改试写内容');
  }
}

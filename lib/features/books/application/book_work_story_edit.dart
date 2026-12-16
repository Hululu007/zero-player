part of 'book_chapter_variants.dart';

typedef BookWorkStoryFact = ({BookStoryEntry entry, VersionAnchor evidence});

typedef _WorkStoryText = ({
  String branch,
  String revision,
  bool baseOnly,
  String body,
});

typedef _StoryEdit = ({
  Map<String, BookWorkBranch> index,
  BookWorkBranch work,
  String? catalogDigest,
  int chapterCount,
  int chapterNumber,
  BookChapterVariants scope,
  _WorkStoryText text,
  Map<String, String> pins,
  String key,
});

extension BookWorkStoryEditing on BookChapterVariants {
  Future<BookWorkBranch> saveWorkStoryEntry({
    required BookWorkBranch expected,
    required String chapterId,
    required BookStoryEntry entry,
    required String? entryDigest,
    required CancellationToken token,
    VersionAnchor? evidence,
    Future<void> Function()? validateSource,
  }) => _writeWorkStory(
    expected: expected,
    chapterId: chapterId,
    id: entry.id,
    entryDigest: entryDigest,
    token: token,
    evidence: evidence,
    validateSource: validateSource,
    update: (id, revision, current) {
      if (current?.locked == true) throw const FormatException('请先解锁该条目');
      return entry.identify(
        id,
        revision,
        locked: false,
        retiredFrom: current?.retiredFrom,
        draftEvidence: current?.revision == revision
            ? current?.draftEvidence
            : null,
      );
    },
  );

  Future<BookWorkBranch> addWorkStoryFacts({
    required BookWorkBranch expected,
    required List<BookWorkStoryFact> facts,
    required CancellationToken token,
    required Future<void> Function() revalidate,
  }) {
    final selected = List<BookWorkStoryFact>.unmodifiable(facts);
    if (selected.isEmpty || selected.length > BookStoryCandidate.limit) {
      throw const FormatException('请选择有效的候选设定');
    }
    return _withBranchAccess(token, (require) async {
      await revalidate();
      require();
      final edit = await _prepareStoryEdit(
        expected,
        chapter.id,
        token,
        require,
      );
      final (
        :work,
        :scope,
        :text,
        :pins,
        :key,
        index: _,
        catalogDigest: _,
        chapterCount: _,
        chapterNumber: _,
      ) = edit;
      final additions = <String, BookStoryEntry>{};
      for (final (:entry, :evidence) in selected) {
        require();
        if (entry.kind != BookStoryEntryKind.fact ||
            entry.id.isNotEmpty ||
            entry.locked ||
            entry.retiredFrom != null ||
            entry.draftEvidence != null) {
          throw const FormatException('候选只能新增事实');
        }
        final checked = scope._checkedStoryEntry(
          entry.identify(
            text.revision,
            text.revision,
            activeChapters:
                entry.activeChapters ?? (first: edit.chapterNumber, last: null),
          ),
          work,
          text,
          evidence,
          edit.chapterCount,
        );
        final id = versionTextDigest(
          jsonEncode([
            'story-fact-v1',
            chapter.id,
            checked.toJson()..remove('checked'),
          ]),
        );
        if (!pins.containsKey(id)) {
          additions[id] = checked.identify(id, text.revision);
        }
      }
      if (pins.length + additions.length > 200) {
        throw const FormatException('此章设定与提纲已达到数量上限');
      }
      final check = _storyEditCheck(edit, additions.values, require);
      check();
      if (additions.isEmpty) return work;
      books.store.db.beforeCommit(check);
      for (final item in additions.entries) {
        check();
        pins[item.key] = await scope._appendStoryRevision(
          key,
          item.value,
          null,
        );
      }
      return _saveStoryEdit(edit, check);
    });
  }

  Future<BookWorkBranch> lockWorkStoryEntry({
    required BookWorkBranch expected,
    required String chapterId,
    required String id,
    required String entryDigest,
    required bool locked,
    required CancellationToken token,
  }) => _writeWorkStory(
    expected: expected,
    chapterId: chapterId,
    id: id,
    entryDigest: entryDigest,
    token: token,
    update: (_, _, current) =>
        current!.identify(id, current.revision, locked: locked),
  );

  Future<BookWorkBranch> _writeWorkStory({
    required BookWorkBranch expected,
    required String chapterId,
    required String id,
    required String? entryDigest,
    required CancellationToken token,
    required BookStoryEntry Function(String, String, BookStoryEntry?) update,
    VersionAnchor? evidence,
    Future<void> Function()? validateSource,
  }) => _withBranchAccess(token, (require) async {
    if (validateSource != null) await validateSource();
    final edit = await _prepareStoryEdit(expected, chapterId, token, require);
    final (
      :work,
      :scope,
      :text,
      :pins,
      :key,
      index: _,
      catalogDigest: _,
      chapterCount: _,
      chapterNumber: _,
    ) = edit;
    final parent = pins[id];
    final existing = parent == null
        ? null
        : await scope._loadStoryRevision(key, id, parent);
    if (existing?.digest != entryDigest || id.isNotEmpty && existing == null) {
      throw const FormatException('该条目已变化，请重新打开');
    }
    if (existing == null && pins.length >= 200) {
      throw const FormatException('此章设定与提纲已达到数量上限');
    }
    final noteId =
        existing?.id ??
        versionTextDigest(
          jsonEncode([work.id, work.head, chapterId, pins.length]),
        );
    final entry = scope._checkedStoryEntry(
      update(noteId, text.revision, existing),
      work,
      text,
      evidence,
      edit.chapterCount,
    );
    final check = _storyEditCheck(edit, [entry, ?existing], require);
    check();
    if (existing?.digest == entry.digest) return work;
    books.store.db.beforeCommit(check);
    pins[noteId] = await scope._appendStoryRevision(key, entry, parent);
    return _saveStoryEdit(edit, check);
  });

  Future<_StoryEdit> _prepareStoryEdit(
    BookWorkBranch expected,
    String chapterId,
    CancellationToken token,
    void Function() require,
  ) async {
    final index = await _workIndex();
    final work = _requireWorkBranch(index, expected.id);
    if (work != expected ||
        work.state != BookWorkBranchState.active ||
        work.head == null ||
        work.count >= BookWorkBranches._historyLimit) {
      throw const FormatException('分支版本已变化，请重新打开');
    }
    final head = (await _lastWorkChange(index, work))!;
    final base = await _readWorkCatalog(head.catalog);
    final catalog = base?.chapters ?? await _currentWorkCatalog();
    final indexInBook = catalog.indexWhere((item) => item.id == chapterId);
    if (indexInBook < 0) throw const FormatException('所选章节已变化，请重新打开');
    final item = catalog[indexInBook];
    final selections = await _workSelections(index, work, work.head!, require);
    final selected = selections[chapterId];
    final scope = BookChapterVariants(
      books,
      book,
      item,
      stillAllowed: stillAllowed,
    );
    final proof =
        base?.proofs[chapterId] ??
        _readingFingerprint(work, work.head!, chapterId);
    final text = await scope._storyTextForEdit(selected, proof, token);
    final key = scope._storyKey(text.branch);
    final pins = selected?.story == null
        ? <String, String>{}
        : await scope._readStoryPinReferences(selected!, token);
    require();
    return (
      index: index,
      work: work,
      catalogDigest: await scope._catalogAfterEdit(
        head.catalog,
        catalog,
        base?.proofs,
        selected == null ? proof : null,
        require,
      ),
      scope: scope,
      text: text,
      pins: pins,
      key: key,
      chapterCount: catalog.length,
      chapterNumber: indexInBook + 1,
    );
  }

  void Function() _storyEditCheck(
    _StoryEdit edit,
    Iterable<BookStoryEntry> entries,
    void Function() require,
  ) => () {
    require();
    books.requireBook(book, edit.scope.chapter);
    if (!books.policy.textAllowed(edit.work.name) ||
        entries.any((entry) => !books.policy.textAllowed(entry.searchable))) {
      throw const ContentBlocked();
    }
  };

  Future<BookWorkBranch> _saveStoryEdit(
    _StoryEdit edit,
    void Function() check,
  ) async {
    final (
      :index,
      :work,
      :catalogDigest,
      :scope,
      :text,
      :pins,
      :key,
      chapterCount: _,
      chapterNumber: _,
    ) = edit;
    final pinned = await scope._storeWorkStoryPins(key, pins, check);
    return _commitWorkChange(index, work.id, work.name, (
      parent: work.head,
      number: work.count + 1,
      chapter: scope.chapter.id,
      branch: text.branch,
      revision: text.revision,
      story: pinned,
      catalog: catalogDigest,
      restoredFrom: null,
      baseOnly: text.baseOnly,
      stage: null,
    ), check);
  }

  Future<_WorkStoryText> _storyTextForEdit(
    _WorkChange? selected,
    String? proof,
    CancellationToken token,
  ) async {
    if (selected != null) {
      final text = await read(
        branchId: selected.branch,
        revision: selected.revision,
        token: token,
      );
      return (
        branch: selected.branch,
        revision: selected.revision,
        baseOnly: selected.baseOnly,
        body: text.modified,
      );
    }
    if (proof == null) throw const FormatException('此版本缺少本章底本');
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).readBranch(book, chapter, token, fingerprint: proof);
    final branch = versionTextDigest(
      jsonEncode([book.id, chapter.id, 'workBase', proof]),
    );
    return (
      branch: branch,
      revision: await _writeWorkBase(branch, snapshot),
      baseOnly: true,
      body: snapshot.body,
    );
  }

  BookStoryEntry _checkedStoryEntry(
    BookStoryEntry entry,
    BookWorkBranch branch,
    _WorkStoryText text,
    VersionAnchor? anchor,
    int chapterCount,
  ) {
    if (entry.activeChapters case final range?
        when range.first > chapterCount || (range.last ?? 0) > chapterCount) {
      throw const FormatException('设定或提纲范围超出当前目录');
    }
    if (anchor != null) {
      final source = workDraftChapter(
        book.id,
        chapter.id,
        liveWorkReadingScope(branch.id, branch.head!),
        text.body,
      );
      if (!source.resolves(anchor)) {
        throw const FormatException('证据选区已变化，请重新选择');
      }
      entry = entry.identify(
        entry.id,
        text.revision,
        draftEvidence: (
          start: anchor.start,
          end: anchor.end,
          digest: versionTextDigest(anchor.quote),
        ),
      );
    }
    return BookStoryEntry.fromJson(entry.toJson());
  }
}

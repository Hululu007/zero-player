part of 'book_chapter_variants.dart';

typedef BookWorkFork = ({String branch, String revision, int number});

enum BookWorkBranchState { active, archived, removed }

typedef BookWorkBranch = ({
  String id,
  String name,
  String? head,
  int count,
  BookWorkFork? fork,
  BookWorkBranchState state,
});
typedef BookWorkChapter = ({
  BookChapter chapter,
  String branch,
  String revision,
});
typedef BookWorkRevision = ({
  String id,
  int number,
  String chapterId,
  String? restoredFrom,
});

typedef _WorkChange = ({
  String? parent,
  int number,
  String chapter,
  String branch,
  String revision,
  String? story,
  String? catalog,
  String? restoredFrom,
  bool baseOnly,
  BookWorkStageCheckpoint? stage,
});

final _workHash = RegExp(r'^[0-9a-f]{64}$');

/// Whole-work branches store chapter revision references. The newest reference
/// for a chapter at each historical head determines that chapter's edition.
extension BookWorkBranches on BookChapterVariants {
  String get _workPrefix => 'books_variants:${book.id}:work';
  String get _workIndexKey => '$_workPrefix:index';
  static const _workLimit = 200;
  static const _historyLimit = 20000;
  static const historyPageSize = 40;

  Future<List<BookWorkBranch>> workBranches(
    CancellationToken token, {
    bool includeArchived = false,
  }) => _operate(
    token,
    (_, _) async => [
      for (final branch in (await _workIndex()).values)
        if ((branch.state == BookWorkBranchState.active ||
                includeArchived &&
                    branch.state == BookWorkBranchState.archived) &&
            books.policy.textAllowed(branch.name))
          branch,
    ],
  );

  Future<BookWorkBranch> createWorkBranch(
    String name,
    CancellationToken token,
  ) => _operate(token, (_, require) async {
    final label = bookLabel(name, 81);
    final check = _checkWorkLabel(label, require);
    final index = await _workIndex();
    final id = _newWorkId(index, label);
    final BookWorkBranch created = (
      id: id,
      name: label,
      head: null,
      count: 0,
      fork: null,
      state: BookWorkBranchState.active,
    );
    index[id] = created;
    check();
    books.store.db.beforeCommit(check);
    await _saveWorkIndex(index);
    return created;
  });

  Future<BookWorkBranch> forkWorkBranch({
    required BookWorkBranch source,
    required String revision,
    required String name,
    required CancellationToken token,
  }) => _operate(token, (_, require) async {
    final index = await _workIndex();
    if (_requireWorkBranch(index, source.id) != source) {
      throw const FormatException('全书分支已变化，请重新打开');
    }
    final label = bookLabel(name, 81);
    final check = _checkWorkLabel(label, require);
    check();
    final id = _newWorkId(index, label);
    final selected = await _readableWorkChange(index, source, revision, token);
    final BookWorkBranch fork = (
      id: id,
      name: label,
      head: revision,
      count: selected.number,
      fork: (branch: source.id, revision: revision, number: selected.number),
      state: BookWorkBranchState.active,
    );
    check();
    books.store.db.beforeCommit(check);
    index[id] = fork;
    await _saveWorkIndex(index);
    return fork;
  });

  Future<BookWorkBranch> addChapterToWorkBranch({
    required String chapterBranchId,
    required String chapterRevision,
    required CancellationToken token,
    BookWorkBranch? existing,
    String? newName,
  }) => _operate(token, (snapshot, require) async {
    await _readRevision(
      require,
      chapterBranchId,
      chapterRevision,
      token,
      current: snapshot,
    );
    final index = await _workIndex();
    final label = existing?.name ?? bookLabel(newName, 81);
    final check = _checkWorkLabel(label, require);

    check();
    final id = existing?.id ?? _newWorkId(index, label);
    final before = index[id];
    if (before != existing) throw const FormatException('全书分支已变化，请重新打开');
    if (before != null && before.state != BookWorkBranchState.active) {
      throw const FormatException('请先恢复归档的分支');
    }
    if ((before?.count ?? 0) >= _historyLimit) {
      throw const FormatException('全书分支已达到数量上限');
    }
    final story = await _pinWorkStory(chapterBranchId, check);
    final last = before == null ? null : await _lastWorkChange(index, before);
    if (last?.chapter == chapter.id &&
        last?.branch == chapterBranchId &&
        last?.revision == chapterRevision &&
        last?.story == story) {
      return before!;
    }
    final base = await _pinCatalog(last?.catalog, check);
    final change = (
      parent: before?.head,
      number: (before?.count ?? 0) + 1,
      chapter: chapter.id,
      branch: chapterBranchId,
      revision: chapterRevision,
      story: story,
      catalog: base,
      restoredFrom: null,
      baseOnly: false,
      stage: null,
    );
    return _commitWorkChange(index, id, label, change, check);
  });

  Future<_WorkChange?> _lastWorkChange(
    Map<String, BookWorkBranch> index,
    BookWorkBranch branch,
  ) async {
    final head = branch.head;
    if (head == null) return null;
    final last = await _workChange(index, branch, head);
    if (last.number != branch.count) throw _invalidWork;
    return last;
  }

  Future<BookWorkBranch> _commitWorkChange(
    Map<String, BookWorkBranch> index,
    String id,
    String label,
    _WorkChange change,
    void Function() check,
  ) async {
    final updated = await _appendWorkChange(index, id, label, change, check);
    await _saveWorkIndex(index);
    return updated;
  }

  /// Append immutable versions in the caller's transaction. A batch only
  /// needs to persist the book-wide branch index after its final version.
  Future<BookWorkBranch> _appendWorkChange(
    Map<String, BookWorkBranch> index,
    String id,
    String label,
    _WorkChange change,
    void Function() check,
  ) async {
    final head = _workDigest(id, change);
    final BookWorkBranch updated = (
      id: id,
      name: label,
      head: head,
      count: change.number,
      fork: index[id]?.fork,
      state: index[id]?.state ?? BookWorkBranchState.active,
    );
    index[id] = updated;
    check();
    final store = books.store;
    store.db.beforeCommit(check);
    await store.writeBookValue(
      book,
      '$_workPrefix:history:$head',
      _encodeChange(change),
    );
    return updated;
  }

  void Function() _checkWorkLabel(String label, void Function() require) {
    if (label.isEmpty || label.length > 80) {
      throw const FormatException('请输入有效的全书分支名称');
    }
    return () {
      require();
      if (!books.policy.textAllowed(label)) throw const ContentBlocked();
    };
  }

  Future<void> _saveWorkIndex(Map<String, BookWorkBranch> index) =>
      books.store.writeBookValue(book, _workIndexKey, {
        for (final branch in index.values)
          branch.id: {
            'name': branch.name,
            'head': branch.head,
            'count': branch.count,
            if (branch.state != BookWorkBranchState.active)
              'state': branch.state.name,
            if (branch.fork case final fork?)
              'fork': [fork.branch, fork.revision, fork.number],
          },
      });

  Future<List<BookWorkRevision>> workHistory(
    String branchId,
    CancellationToken token, {
    String? before,
  }) => _operate(token, (_, require) async {
    final index = await _workIndex();
    final branch = _requireWorkBranch(index, branchId);
    final page = await _workHistoryPage(index, branch, before, require);
    return [
      for (final entry in page.entries) _revisionOf(entry.key, entry.value),
    ];
  });

  BookWorkRevision _revisionOf(String id, _WorkChange change) => (
    id: id,
    number: change.number,
    chapterId: change.chapter,
    restoredFrom: change.restoredFrom,
  );

  Future<Map<String, _WorkChange>> _workHistoryPage(
    Map<String, BookWorkBranch> index,
    BookWorkBranch branch,
    String? before,
    void Function() require,
  ) async {
    final start = before == null
        ? null
        : await _workChange(index, branch, before);
    var cursor = start == null ? branch.head : start.parent;
    var number = start == null ? branch.count : start.number - 1;
    final result = <String, _WorkChange>{};
    while (cursor != null && result.length < historyPageSize) {
      require();
      final change = await _workChange(index, branch, cursor);
      if (change.number != number--) throw _invalidWork;
      result[cursor] = change;
      cursor = change.parent;
    }
    require();
    return result;
  }

  Future<List<BookWorkChapter>> workChapters(
    String branchId,
    String revision,
    CancellationToken token,
  ) async => (await workEdition(branchId, revision, token)).changed;

  Future<BookChapterRevision> readWorkChapter(
    BookWorkChapter selection,
    CancellationToken token,
  ) =>
      BookChapterVariants(
        books,
        book,
        selection.chapter,
        stillAllowed: stillAllowed,
      ).read(
        branchId: selection.branch,
        revision: selection.revision,
        token: token,
      );

  Future<BookWorkEdition> workEdition(
    String branchId,
    String revision,
    CancellationToken token,
  ) => _operate(token, (_, require) async {
    final index = await _workIndex();
    final branch = _requireWorkBranch(index, branchId);
    final change = await _workChange(index, branch, revision);
    return _workEdition(index, branch, revision, change, require);
  });

  Future<
    ({
      BookWorkBranch branch,
      BookWorkRevision revision,
      BookWorkEdition edition,
    })
  >
  openWorkVersion(String branchId, String? saved, CancellationToken token) =>
      _withBranchAccess(token, (require) async {
        final index = await _workIndex();
        final branch = _requireWorkBranch(index, branchId);
        final revision = saved ?? branch.head;
        if (revision == null || !books.policy.textAllowed(branch.name)) {
          throw const FormatException('该分支版本暂不可用');
        }
        final change = await _workChange(index, branch, revision);
        final edition = await _workEdition(
          index,
          branch,
          revision,
          change,
          require,
          verifyHeadWith: token,
        );
        return (
          branch: branch,
          revision: (
            id: revision,
            number: change.number,
            chapterId: change.chapter,
            restoredFrom: change.restoredFrom,
          ),
          edition: edition,
        );
      }, readOnly: true);

  Future<BookWorkEdition> _workEdition(
    Map<String, BookWorkBranch> index,
    BookWorkBranch branch,
    String revision,
    _WorkChange change,
    void Function() require, {
    CancellationToken? verifyHeadWith,
  }) async {
    final base = await _readWorkCatalog(change.catalog);
    final catalog = base?.chapters ?? await _currentWorkCatalog();
    if (verifyHeadWith != null) {
      await _requireReadableWorkChapter(change, catalog, verifyHeadWith);
    }
    final checkpoints = <BookWorkStageCheckpointRef>[];
    final changes = await _workSelections(
      index,
      branch,
      revision,
      require,
      checkpoints: checkpoints,
    );
    final result = [
      for (final chapter in catalog)
        if (changes[chapter.id] case final change?)
          (chapter: chapter, branch: change.branch, revision: change.revision),
    ];
    require();
    if (result.length != changes.length) {
      throw const FormatException('目录缺少分支引用的章节');
    }
    for (final item in result) {
      books.requireBook(book, item.chapter);
    }
    final stageFacts = await _readStageFactRecords(
      changes,
      checkpoints.expand(
        (item) =>
            item.checkpoint.inputs?.facts ?? const <BookWorkStageFactUse>[],
      ),
      require,
    );
    return (
      catalog: List<BookChapter>.unmodifiable(catalog),
      changed: List<BookWorkChapter>.unmodifiable(result),
      proofs: base?.proofs,
      baseOnly: Set<String>.unmodifiable([
        for (final entry in changes.entries)
          if (entry.value.baseOnly) entry.key,
      ]),
      storyPins: Map<String, String>.unmodifiable({
        for (final item in changes.values) item.chapter: ?item.story,
      }),
      stageCheckpoints: List<BookWorkStageCheckpointRef>.unmodifiable(
        checkpoints,
      ),
      stageFacts: stageFacts,
    );
  }

  Future<Map<String, _WorkChange>> _workSelections(
    Map<String, BookWorkBranch> index,
    BookWorkBranch branch,
    String revision,
    void Function() require, {
    List<BookWorkStageCheckpointRef>? checkpoints,
    void Function(_WorkChange)? visit,
  }) async {
    final changes = <String, _WorkChange>{};
    String? cursor = revision;
    var ceiling = _historyLimit + 1;
    int? expected;
    while (cursor != null) {
      require();
      final page = await books.store.readWorkSelectionHistory(
        book,
        cursor,
        require,
      );
      if (page.isEmpty) throw _invalidWork;
      for (final record in page) {
        require();
        if (record.revision != cursor) throw _invalidWork;
        final change = _decodeWorkChange(
          index,
          branch,
          record.revision,
          record.value,
        );
        if (change.number >= ceiling ||
            expected != null && change.number != expected) {
          throw _invalidWork;
        }
        ceiling = change.number;
        if (change.restoredFrom case final restored?) {
          cursor = restored;
          expected = null;
        } else {
          cursor = change.parent;
          expected = change.number - 1;
          changes.putIfAbsent(change.chapter, () => change);
          visit?.call(change);
          if (change.stage case final checkpoint?) {
            checkpoints?.add((
              revision: record.revision,
              version: change.number,
              checkpoint: checkpoint,
            ));
          }
        }
      }
    }
    return changes;
  }

  Future<Map<String, BookWorkBranch>> _workIndex() async {
    final raw = await books.store.readBookValue(book, _workIndexKey);
    if (raw == null) return {};
    if (raw is! Map || raw.length > _workLimit) throw _invalidWork;
    final index = <String, BookWorkBranch>{};
    for (final item in raw.entries) {
      if (item
          case MapEntry(
            key: final String id,
            value: {
              'name': final String label,
              'head': final String? head,
              'count': final int count,
            },
          )
          when label.trim().isNotEmpty &&
              label.length <= 80 &&
              _workHash.hasMatch(id) &&
              (head == null
                  ? count == 0
                  : _workHash.hasMatch(head) &&
                        count > 0 &&
                        count <= _historyLimit)) {
        final fork = _decodeWorkFork(
          (item.value as Map)['fork'],
          id,
          count,
          head,
        );
        final state = switch ((item.value as Map)['state']) {
          null => BookWorkBranchState.active,
          'archived' => BookWorkBranchState.archived,
          'removed' => BookWorkBranchState.removed,
          _ => throw _invalidWork,
        };
        index[id] = (
          id: id,
          name: label,
          head: head,
          count: count,
          fork: fork,
          state: state,
        );
      } else {
        throw _invalidWork;
      }
    }
    return index;
  }

  BookWorkFork? _decodeWorkFork(
    Object? raw,
    String id,
    int count,
    String? head,
  ) {
    if (raw == null) return null;
    if (raw case [final String branch, final String revision, final int number]
        when branch != id &&
            _workHash.hasMatch(branch) &&
            _workHash.hasMatch(revision) &&
            number > 0 &&
            number <= count &&
            (number < count || head == revision)) {
      return (branch: branch, revision: revision, number: number);
    }
    throw _invalidWork;
  }

  BookWorkBranch _requireWorkBranch(
    Map<String, BookWorkBranch> index,
    String id,
  ) {
    final branch = index[id];
    if (branch == null || branch.state == BookWorkBranchState.removed) {
      throw const FormatException('全书分支已移除');
    }
    if (!books.policy.textAllowed(branch.name)) throw const ContentBlocked();
    return branch;
  }

  Future<_WorkChange> _workChange(
    Map<String, BookWorkBranch> index,
    BookWorkBranch work,
    String digest,
  ) async {
    if (!_workHash.hasMatch(digest)) throw _invalidWork;
    final raw = await books.store.readBookValue(
      book,
      '$_workPrefix:history:$digest',
    );
    return _decodeWorkChange(index, work, digest, raw);
  }

  _WorkChange _decodeWorkChange(
    Map<String, BookWorkBranch> index,
    BookWorkBranch work,
    String digest,
    Object? raw,
  ) {
    if (raw
        case [
          final String? parent,
          final int number,
          final String chapter,
          final String branch,
          final String revision,
          ...final metadata,
        ]
        when number > 0 &&
            number <= _historyLimit &&
            (parent == null
                ? number == 1
                : number > 1 && _workHash.hasMatch(parent)) &&
            _workHash.hasMatch(branch) &&
            _workHash.hasMatch(revision)) {
      final (catalog, story, restoredFrom, baseOnly, stage) =
          _decodeWorkMetadata(metadata);
      if (restoredFrom != null && parent == null) throw _invalidWork;
      if (baseOnly && (catalog == null || story == null)) throw _invalidWork;
      if (stage != null &&
          (restoredFrom != null ||
              baseOnly ||
              stage.members.length > number ||
              stage.members.last != (chapter: chapter, revision: revision))) {
        throw _invalidWork;
      }
      final change = (
        parent: parent,
        number: number,
        chapter: chapter,
        branch: branch,
        revision: revision,
        story: story,
        catalog: catalog,
        restoredFrom: restoredFrom,
        baseOnly: baseOnly,
        stage: stage,
      );
      final owner = _workRevisionOwner(index, work, digest, number);
      if (_workDigest(owner, change) == digest) return change;
    }
    throw _invalidWork;
  }

  String _workRevisionOwner(
    Map<String, BookWorkBranch> index,
    BookWorkBranch work,
    String digest,
    int number,
  ) {
    var current = work;
    // Every fork predates its child. Bound traversal for damaged records.
    for (var visited = 0; visited < index.length; visited++) {
      if (number > current.count ||
          number == current.count && digest != current.head) {
        throw _invalidWork;
      }
      final fork = current.fork;
      if (fork == null || number > fork.number) return current.id;
      if (number == fork.number && digest != fork.revision) throw _invalidWork;
      current = index[fork.branch] ?? (throw _invalidWork);
    }
    throw _invalidWork;
  }

  (String?, String?, String?, bool, BookWorkStageCheckpoint?)
  _decodeWorkMetadata(List metadata) => switch (metadata) {
    [] => (null, null, null, false, null),
    [final String pin] when _workHash.hasMatch(pin) => (
      null,
      pin,
      null,
      false,
      null,
    ),
    [final Map fields]
        when (fields['catalog'] != null ||
                fields['restoredFrom'] != null ||
                fields['stage'] != null) &&
            (fields['baseOnly'] == null || fields['baseOnly'] == true) =>
      (
        _workReference(fields['catalog']),
        _workReference(fields['story']),
        _workReference(fields['restoredFrom']),
        fields['baseOnly'] == true,
        fields['stage'] == null
            ? null
            : BookWorkStageCheckpoint.fromJson(fields['stage']),
      ),
    _ => throw _invalidWork,
  };

  String? _workReference(Object? raw) => switch (raw) {
    null => null,
    final String value when _workHash.hasMatch(value) => value,
    _ => throw _invalidWork,
  };

  String _workDigest(String branch, _WorkChange change) =>
      versionTextDigest(jsonEncode([branch, ..._encodeChange(change)]));

  List<Object?> _encodeChange(_WorkChange change) => [
    change.parent,
    change.number,
    change.chapter,
    change.branch,
    change.revision,
    if (change.catalog != null ||
        change.restoredFrom != null ||
        change.stage != null)
      {
        'catalog': ?change.catalog,
        'story': ?change.story,
        'restoredFrom': ?change.restoredFrom,
        if (change.baseOnly) 'baseOnly': true,
        if (change.stage case final checkpoint?) 'stage': checkpoint.toJson(),
      }
    else
      ?change.story,
  ];

  static const _invalidWork = FormatException('全书分支的版本记录损坏');
}

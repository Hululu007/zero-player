part of 'book_chapter_variants.dart';

extension BookWorkManagement on BookChapterVariants {
  Future<BookWorkBranch?> editableWorkBranch(
    String branchId,
    String revision,
    CancellationToken token,
  ) => _withBranchAccess(token, (require) async {
    final branch = _requireWorkBranch(await _workIndex(), branchId);
    require();
    return branch.state == BookWorkBranchState.active && branch.head == revision
        ? branch
        : null;
  }, readOnly: true);

  Future<void> requireReadableWorkBranch(
    String id,
    CancellationToken token,
  ) async {
    token.check();
    _requireWorkBranch(await _workIndex(), id);
    token.check();
  }

  Future<BookWorkBranch> updateWorkBranch({
    required BookWorkBranch expected,
    required CancellationToken token,
    String? name,
    BookWorkBranchState? state,
  }) => _operate(token, (_, require) async {
    final index = await _workIndex();
    final current = _requireWorkBranch(index, expected.id);
    if (current != expected) throw const FormatException('全书分支已变化，请重新打开');
    final label = name == null ? current.name : bookLabel(name, 81);
    final check = _checkWorkLabel(label, require);
    final next = state ?? current.state;
    if (label != current.name) {
      _requireUniqueWorkName(index, label, except: current.id);
    }
    final BookWorkBranch updated = (
      id: current.id,
      name: label,
      head: current.head,
      count: current.count,
      fork: current.fork,
      state: next,
    );
    check();
    if (updated == current) return current;
    index[current.id] = updated;
    if (next == BookWorkBranchState.removed) {
      _pruneUnreferencedBranchRecords(index);
    }
    books.store.db.beforeCommit(check);
    await _saveWorkIndex(index);
    return updated;
  });

  Future<BookWorkBranch> rollbackWorkBranch({
    required BookWorkBranch expected,
    required String revision,
    required CancellationToken token,
  }) => _operate(token, (_, require) async {
    final index = await _workIndex();
    final current = _requireWorkBranch(index, expected.id);
    if (current != expected || current.state != BookWorkBranchState.active) {
      throw const FormatException('全书分支已变化，请重新打开');
    }
    if (revision == current.head ||
        current.count >= BookWorkBranches._historyLimit) {
      throw const FormatException('无法回退到此版本');
    }
    final selected = await _readableWorkChange(index, current, revision, token);
    if (selected.number >= current.count) {
      throw const FormatException('无法回退到此版本');
    }
    final check = _checkWorkLabel(current.name, require);
    return _commitWorkChange(index, current.id, current.name, (
      parent: current.head,
      number: current.count + 1,
      chapter: selected.chapter,
      branch: selected.branch,
      revision: selected.revision,
      story: selected.story,
      catalog: selected.catalog,
      restoredFrom: revision,
      baseOnly: selected.baseOnly,
      stage: null,
    ), check);
  });

  Future<_WorkChange> _readableWorkChange(
    Map<String, BookWorkBranch> index,
    BookWorkBranch branch,
    String revision,
    CancellationToken token,
  ) async {
    final selected = await _workChange(index, branch, revision);
    final catalog =
        (await _readWorkCatalog(selected.catalog))?.chapters ??
        await _currentWorkCatalog();
    await _requireReadableWorkChapter(selected, catalog, token);
    return selected;
  }

  Future<void> _requireReadableWorkChapter(
    _WorkChange selected,
    List<BookChapter> catalog,
    CancellationToken token,
  ) async {
    final item = catalog
        .where((item) => item.id == selected.chapter)
        .firstOrNull;
    if (item == null) throw const FormatException('目录缺少此分支的历史章节');
    await readWorkChapter((
      chapter: item,
      branch: selected.branch,
      revision: selected.revision,
    ), token);
  }

  String _newWorkId(Map<String, BookWorkBranch> index, String name) {
    _requireUniqueWorkName(index, name);
    if (index.length >= BookWorkBranches._workLimit) {
      throw const FormatException('全书分支已达到数量上限');
    }
    final random = Random.secure();
    final id = versionTextDigest(
      jsonEncode(List.generate(32, (_) => random.nextInt(256))),
    );
    if (index.containsKey(id)) throw const FormatException('请重试建立分支');
    return id;
  }

  void _requireUniqueWorkName(
    Map<String, BookWorkBranch> index,
    String label, {
    String? except,
  }) {
    if (index.values.any(
      (item) =>
          item.id != except &&
          item.state != BookWorkBranchState.removed &&
          bookLabel(item.name, 80) == label,
    )) {
      throw const FormatException('全书分支名称已存在');
    }
  }

  void _pruneUnreferencedBranchRecords(Map<String, BookWorkBranch> index) {
    final retained = <String>{};
    for (final branch in index.values) {
      if (branch.state == BookWorkBranchState.removed) continue;
      var fork = branch.fork;
      while (fork != null && retained.add(fork.branch)) {
        fork = index[fork.branch]?.fork;
      }
    }
    // Child revisions continue to resolve through the original owner records.
    index.removeWhere(
      (id, item) =>
          item.state == BookWorkBranchState.removed && !retained.contains(id),
    );
  }
}

part of 'book_chapter_version_dialog.dart';

Future<bool> _includeWorkChapter(
  BuildContext context, {
  required BookChapterVariants variants,
  required BookChapterBranch chapterBranch,
  required String chapterRevision,
  required CancellationToken token,
  required bool Function() allowed,
  required Listenable accessChanges,
}) async {
  final branches = await variants.workBranches(token);
  if (!context.mounted || !allowed()) return false;
  final chosen = await showDialog<({String? name, BookWorkBranch? branch})>(
    context: context,
    builder: (_) =>
        _versionAccess(allowed, accessChanges, _WorkChoice(branches)),
  );
  if (!context.mounted || !allowed() || chosen == null) return false;
  await variants.addChapterToWorkBranch(
    chapterBranchId: chapterBranch.id,
    chapterRevision: chapterRevision,
    token: token,
    existing: chosen.branch,
    newName: chosen.name,
  );
  return true;
}

Future<void> showBookWorkBranches(
  BuildContext context, {
  required BookChapterVariants variants,
  required List<BookChapter> catalog,
  required CancellationToken token,
  required bool Function() allowed,
  required Listenable accessChanges,
  required OpenWorkReading openReading,
}) async {
  final branches = await variants.workBranches(token, includeArchived: true);
  if (!context.mounted || !allowed()) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _versionAccess(
      allowed,
      accessChanges,
      _WorkHistoryDialog(
        branches: branches,
        chapters: {
          for (final chapter in catalog)
            if (variants.books.policy.textAllowed(chapter.title))
              chapter.id: chapter.title,
        },
        create: (current) async {
          final name = await chooseBookWorkBranchName(
            current,
            '新建空分支',
            allowed,
            accessChanges,
          );
          if (name == null || !current.mounted || !allowed()) return null;
          return variants.createWorkBranch(name, token);
        },
        manage: (current, branch) => _manageWorkBranch(
          current,
          variants,
          branch,
          token,
          allowed,
          accessChanges,
        ),
        load: (branch, before) =>
            variants.workTimeline(branch, token, before: before),
        readLatest: (current, branch) async {
          final latest = await variants.openWorkVersion(branch.id, null, token);
          if (!current.mounted || !allowed()) return null;
          await openReading(
            current,
            BookWorkReading.fromWork(
              variants: variants,
              branch: latest.branch,
              revision: latest.revision,
              edition: latest.edition,
            ),
          );
          if (!current.mounted || !allowed()) return null;
          return variants.workBranches(token, includeArchived: true);
        },
        merge: (target, sources, cancel, complete) => _WorkMergeDialog(
          target: target,
          sources: sources,
          variants: variants,
          token: token,
          allowed: allowed,
          cancel: cancel,
          complete: complete,
        ),
        showEdition: (current, branch, edition) => _showWorkEdition(
          current,
          variants: variants,
          branch: branch,
          edition: edition,
          token: token,
          allowed: allowed,
          accessChanges: accessChanges,
          openReading: openReading,
        ),
      ),
    ),
  );
}

Future<String?> chooseBookWorkBranchName(
  BuildContext context,
  String title,
  bool Function() allowed,
  Listenable accessChanges, {
  String? initialName,
}) async {
  final result = await showDialog<({String? name, BookWorkBranch? branch})>(
    context: context,
    builder: (_) => _versionAccess(
      allowed,
      accessChanges,
      _WorkChoice(const [], nameDialogTitle: title, initialName: initialName),
    ),
  );
  return result?.name;
}

Future<BookWorkBranch?> _showWorkEdition(
  BuildContext context, {
  required BookChapterVariants variants,
  required BookWorkBranch branch,
  required BookWorkRevision edition,
  required CancellationToken token,
  required bool Function() allowed,
  required Listenable accessChanges,
  required OpenWorkReading openReading,
}) async {
  final work = await variants.workEdition(branch.id, edition.id, token);
  if (!context.mounted || !allowed()) return null;
  final reading = BookWorkReading.fromWork(
    variants: variants,
    branch: branch,
    revision: edition,
    edition: work,
  );
  final proofs = work.proofs;
  final missing = proofs == null ? 0 : work.catalog.length - proofs.length;
  Future<BookChapterRevision> read(BookWorkChapter position) =>
      variants.readWorkChapter(position, token);
  Future<int> save(BookTextExportFormat format, bool Function() open) {
    bool visible() => open() && allowed();
    if (supportsLocalTextBranches(variants.book)) {
      return reading.exportPinned(format, token, visible: visible);
    }
    return _saveSelectedWorkVersion(
      variants,
      work,
      branch.name,
      format,
      token,
      read,
      visible,
    );
  }

  return showDialog<BookWorkBranch>(
    context: context,
    builder: (_) => _versionAccess(
      allowed,
      accessChanges,
      _WorkEditionDialog(
        title: '${branch.name} · 版本 ${edition.number}',
        chapters: work.changed,
        baseOnly: work.baseOnly,
        missingBase: missing,
        save: save,
        read: (current) async {
          if (!allowed()) return;
          await openReading(current, reading);
        },
        backup: proofs != null && missing == 0 && edition.id == branch.head
            ? _editionBackup(variants, branch, token, allowed)
            : null,
        fillBase:
            branch.state == BookWorkBranchState.active &&
                edition.id == branch.head &&
                missing > 0
            ? () => variants.fillMissingWorkCatalog(branch, token)
            : null,
        fork: (current) => _forkWorkEdition(
          current,
          variants,
          branch,
          edition,
          token,
          allowed,
          accessChanges,
        ),
        rollback:
            branch.state == BookWorkBranchState.active &&
                edition.id != branch.head
            ? (current) => _rollbackWorkEdition(
                current,
                variants,
                branch,
                edition,
                token,
                allowed,
                accessChanges,
              )
            : null,
        showStory: _editionStoryAction(
          variants,
          branch,
          edition,
          work,
          token,
          allowed,
          accessChanges,
        ),
        showChapter: (current, item) =>
            _showWorkChapter(current, item, read, save, allowed, accessChanges),
      ),
    ),
  );
}

Future<void> Function(bool Function(), bool)? _editionBackup(
  BookChapterVariants variants,
  BookWorkBranch branch,
  CancellationToken token,
  bool Function() allowed,
) {
  final books = variants.books;
  if (books.store.vault.isPrivate(variants.book.id) ||
      books.policy.supervision.enabled ||
      books.policy.supervision.corrupted) {
    return null;
  }
  return (open, allBranches) => variants.backupWorkBranch(
    branch,
    token,
    visible: () => open() && allowed(),
    includeAllBranches: allBranches,
  );
}

Future<BookWorkBranch?> Function(BuildContext)? _editionStoryAction(
  BookChapterVariants variants,
  BookWorkBranch branch,
  BookWorkRevision edition,
  BookWorkEdition work,
  CancellationToken token,
  bool Function() allowed,
  Listenable accessChanges,
) {
  final catalog = work.catalog;
  final index = catalog.indexWhere((item) => item.id == variants.chapter.id);
  if (index < 0) return null;
  return (context) => _showWorkStory(
    context,
    catalog: catalog,
    currentChapter: index + 1,
    load: (start, end, request) => withLinkedCancellation(
      token,
      request,
      (active) => variants.workStory(
        branch.id,
        edition.id,
        active,
        firstChapterId: catalog[start - 1].id,
        lastChapterId: catalog[end - 1].id,
      ),
    ),
    allowed: allowed,
    accessChanges: accessChanges,
    editing:
        branch.state == BookWorkBranchState.active && branch.head == edition.id
        ? (
            variants: variants,
            branch: branch,
            chapters: work.changed,
            writableOriginal: null,
            token: token,
          )
        : null,
  );
}

Future<BookWorkBranch?> _forkWorkEdition(
  BuildContext context,
  BookChapterVariants variants,
  BookWorkBranch branch,
  BookWorkRevision edition,
  CancellationToken token,
  bool Function() allowed,
  Listenable accessChanges,
) async {
  final name = await chooseBookWorkBranchName(
    context,
    '从此版本新建分支',
    allowed,
    accessChanges,
  );
  if (name == null || !context.mounted || !allowed()) return null;
  return variants.forkWorkBranch(
    source: branch,
    revision: edition.id,
    name: name,
    token: token,
  );
}

Future<void> _showWorkChapter(
  BuildContext context,
  BookWorkChapter item,
  Future<BookChapterRevision> Function(BookWorkChapter) read,
  Future<int> Function(BookTextExportFormat, bool Function()) save,
  bool Function() allowed,
  Listenable accessChanges,
) async {
  final text = await read(item);
  if (!context.mounted || !allowed()) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _versionAccess(
      allowed,
      accessChanges,
      _VersionCompare(
        item.chapter.title,
        text.original,
        text.modified,
        saveVersion: save,
      ),
    ),
  );
}

Future<int> _saveSelectedWorkVersion(
  BookChapterVariants variants,
  BookWorkEdition work,
  String label,
  BookTextExportFormat format,
  CancellationToken token,
  Future<BookChapterRevision> Function(BookWorkChapter) read,
  bool Function() visible,
) async {
  final edits = <BookOfflineChapterEdit>[];
  for (final item in work.changed) {
    if (!visible()) throw const RequestCancelled();
    final text = await read(item);
    edits.add((
      chapterId: item.chapter.id,
      sourceDigest: text.sourceDigest,
      proofFingerprint: text.proofFingerprint,
      original: text.original,
      modified: text.modified,
    ));
  }
  return BookOfflineExport(variants.books).save(
    variants.book,
    work.catalog,
    token,
    visible: visible,
    textFormat: format,
    version: (label: label, chapters: edits),
    pinnedBase: work.proofs,
  );
}

final class _WorkChoice extends StatefulWidget {
  const _WorkChoice(this.branches, {this.nameDialogTitle, this.initialName});
  final List<BookWorkBranch> branches;
  final String? nameDialogTitle;
  final String? initialName;

  @override
  State<_WorkChoice> createState() => _WorkChoiceState();
}

final class _WorkChoiceState extends State<_WorkChoice> {
  late final _name = TextEditingController(text: widget.initialName);
  BookWorkBranch? _branch;

  bool get _ready => _branch != null || _name.text.trim().isNotEmpty;

  void _submit() {
    if (!_ready) return;
    Navigator.pop(context, (
      name: _branch == null ? _name.text.trim() : null,
      branch: _branch,
    ));
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    constraints: const BoxConstraints(minWidth: 560, maxWidth: 640),
    insetPadding: const EdgeInsets.all(12),
    title: Text(widget.nameDialogTitle ?? '加入全书分支'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.branches.isNotEmpty)
          DropdownButtonFormField<BookWorkBranch>(
            isExpanded: true,
            initialValue: _branch,
            hint: const Text('新建全书分支'),
            items: [
              const DropdownMenuItem(value: null, child: Text('新建全书分支')),
              for (final branch in widget.branches)
                DropdownMenuItem(
                  value: branch,
                  child: Text(branch.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (branch) => setState(() => _branch = branch),
          ),
        if (_branch == null)
          TextField(
            controller: _name,
            maxLength: 80,
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(labelText: '全书分支名称'),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _ready ? _submit : null,
        child: Text(switch ((widget.nameDialogTitle, widget.initialName)) {
          (null, _) => '加入章节版本',
          (_, null) => '创建',
          _ => '保存名称',
        }),
      ),
    ],
  );
}

final class _WorkHistoryDialog extends StatefulWidget {
  const _WorkHistoryDialog({
    required this.branches,
    required this.chapters,
    required this.load,
    required this.readLatest,
    required this.merge,
    required this.showEdition,
    required this.create,
    required this.manage,
  });
  final List<BookWorkBranch> branches;
  final Map<String, String> chapters;
  final Future<List<BookWorkTimelineItem>> Function(String, String?) load;
  final Future<List<BookWorkBranch>?> Function(BuildContext, BookWorkBranch)
  readLatest;
  final Widget Function(
    BookWorkBranch,
    List<BookWorkBranch>,
    VoidCallback,
    ValueChanged<BookWorkBranch>,
  )
  merge;
  final Future<BookWorkBranch?> Function(
    BuildContext,
    BookWorkBranch,
    BookWorkRevision,
  )
  showEdition;
  final Future<BookWorkBranch?> Function(BuildContext) create;
  final Future<BookWorkBranch?> Function(BuildContext, BookWorkBranch) manage;

  @override
  State<_WorkHistoryDialog> createState() => _WorkHistoryDialogState();
}

final class _WorkHistoryDialogState extends State<_WorkHistoryDialog> {
  late final _branches = [...widget.branches];
  BookWorkBranch? _branch;
  final _revisions = <BookWorkTimelineItem>[];
  bool _busy = false;
  bool _showArchived = false;
  bool _merging = false;
  String? _message;

  Future<void> _load(BookWorkBranch branch) => _run(() async {
    final append = _branch?.id == branch.id;
    final page = await widget.load(
      branch.id,
      append ? _revisions.lastOrNull?.revision.id : null,
    );
    if (!mounted) return;
    setState(() {
      _branch = branch;
      if (!append) _revisions.clear();
      _revisions.addAll(page);
    });
  });

  Future<void> _create() => _run(() async {
    final branch = await widget.create(context);
    if (branch != null && mounted) setState(() => _branches.add(branch));
  });

  Future<void> _manage(BookWorkBranch branch) => _run(() async {
    final updated = await widget.manage(context, branch);
    if (!mounted || updated == null) return;
    setState(() {
      final index = _branches.indexWhere((item) => item.id == updated.id);
      if (updated.state == BookWorkBranchState.removed) {
        _branches.removeAt(index);
      } else {
        _branches[index] = updated;
        _showArchived = updated.state == BookWorkBranchState.archived;
      }
      if (updated.state == branch.state) {
        _branch = updated;
      } else {
        _branch = null;
        _revisions.clear();
      }
    });
  });

  Future<void> _openEdition(BookWorkBranch branch, BookWorkRevision revision) =>
      _run(() async {
        final updated = await widget.showEdition(context, branch, revision);
        if (updated == null || !mounted) return;
        await _refresh(updated);
      });

  Future<void> _readLatest(BookWorkBranch branch) => _run(() async {
    final refreshed = await widget.readLatest(context, branch);
    if (!mounted || refreshed == null) return;
    // The reader can accept revisions or create another branch while open.
    final latest = refreshed.where((b) => b.id == branch.id).firstOrNull;
    setState(() {
      _branches
        ..clear()
        ..addAll(refreshed);
    });
    if (latest == null) {
      _backToList();
    } else if (latest != branch) {
      await _refresh(latest);
    }
  });

  Future<void> _refresh(BookWorkBranch updated) async {
    final before = _branch;
    final merged = _merging;
    final index = _branches.indexWhere((item) => item.id == updated.id);
    if (index < 0) {
      _branches.add(updated);
    } else {
      _branches[index] = updated;
    }
    try {
      final page = await widget.load(updated.id, null);
      if (!mounted) return;
      setState(() {
        _merging = false;
        _branch = updated;
        _showArchived = updated.state == BookWorkBranchState.archived;
        _revisions
          ..clear()
          ..addAll(page);
        if (merged && before != null) {
          _message =
              '已合并 ${updated.count - before.count} 章。'
              '${before.head == null ? '' : '合并前为版本 ${before.count}。'}';
        }
      });
    } catch (_) {
      // A successful commit must not be offered for a second submission.
      if (mounted) _backToList();
      rethrow;
    }
  }

  void _backToList() => setState(() {
    _merging = false;
    _branch = null;
    _message = null;
    _revisions.clear();
  });

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted) setState(() => _message = error.message);
    } on Exception {
      if (mounted) setState(() => _message = '此分支版本暂不可用');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _origin(BookWorkFork fork) {
    final source = _branches.where((b) => b.id == fork.branch).firstOrNull;
    return source == null
        ? '从版本 ${fork.number} 分出'
        : '从版本 ${fork.number} 分出 · ${source.name}';
  }

  Widget _branchList(List<BookWorkBranch> items) {
    if (items.isEmpty) {
      return Center(
        child: Text(_showArchived ? '暂无归档分支' : '从改写草稿创建分支，也可以先建一个空分支。'),
      );
    }
    return ListView.builder(
      key: ValueKey(_showArchived),
      primary: false,
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return ListTile(
          leading: Icon(
            item.fork == null ? Icons.menu_book_outlined : Icons.fork_right,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          selected: item.id == _branch?.id,
          selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
          title: Text(item.name),
          subtitle: Text(
            [
              item.count == 0 ? '空分支' : '${item.count} 个版本',
              if (item.fork case final fork?) _origin(fork),
            ].join(' · '),
          ),
          trailing: const Icon(Icons.chevron_right),
          enabled: !_busy,
          onTap: () {
            if (item.id != _branch?.id) _load(item);
          },
        );
      },
    );
  }

  Widget _branchLink(BookWorkBranch branch, String label, IconData icon) =>
      ActionChip(
        avatar: Icon(icon, size: 18),
        label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        onPressed: _busy ? null : () => _load(branch),
      );

  Widget _timeline(BookWorkBranch branch, bool canMerge) {
    final theme = Theme.of(context);
    final more = (_revisions.lastOrNull?.revision.number ?? 1) > 1;
    final children = <String, List<BookWorkBranch>>{};
    BookWorkBranch? parent;
    for (final other in _branches) {
      if (other.state != branch.state) continue;
      if (branch.fork?.branch == other.id) parent = other;
      if (other.fork case final fork? when fork.branch == branch.id) {
        children.putIfAbsent(fork.revision, () => []).add(other);
      }
    }
    return ListView.builder(
      key: ValueKey((branch.id, branch.head)),
      primary: false,
      itemCount: _revisions.length + 1 + (more ? 1 : 0),
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text('剧情时间线', style: theme.textTheme.titleMedium),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (canMerge)
                        FilledButton.tonal(
                          onPressed: _busy
                              ? null
                              : () => setState(() => _merging = true),
                          child: const Text('合并分支'),
                        ),
                      if (branch.head != null)
                        FilledButton(
                          onPressed: _busy ? null : () => _readLatest(branch),
                          child: const Text('阅读最新版本'),
                        ),
                    ],
                  ),
                ],
              ),
              if (branch.fork case final fork?)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: switch (parent) {
                    final ancestor? => _branchLink(
                      ancestor,
                      _origin(fork),
                      Icons.fork_left,
                    ),
                    null => Text(
                      _origin(fork),
                      style: theme.textTheme.bodySmall,
                    ),
                  },
                ),
              if (_revisions.isEmpty) const Text('此分支还没有章节修订。'),
            ],
          );
        }
        if (index > _revisions.length) {
          return TextButton(
            onPressed: _busy ? null : () => _load(branch),
            child: const Text('更早的版本'),
          );
        }
        final item = _revisions[index - 1];
        final revision = item.revision;
        final latest = branch.head == revision.id;
        final forkPoint = revision.id == branch.fork?.revision;
        final chapter = widget.chapters[revision.chapterId] ?? '章节已移除';
        final detail = [
          if (item.mergedFrom case final source?) '从「$source」合入',
          if (revision.restoredFrom != null)
            '从历史版本回退'
          else if (item.storyOnly)
            '调整设定 · $chapter'
          else
            chapter,
          if (forkPoint) '分支起点',
        ].join(' · ');
        final icon = switch ((
          item.mergedFrom,
          revision.restoredFrom,
          item.storyOnly,
        )) {
          (String _, _, _) => Icons.merge,
          (_, String _, _) => Icons.restore,
          (_, _, true) => Icons.bookmark_border,
          _ => forkPoint ? Icons.fork_right : Icons.edit_outlined,
        };
        final colors = theme.colorScheme;
        return Stack(
          children: [
            if (!latest || revision.number > 1)
              PositionedDirectional(
                start: 23,
                top: latest ? 30 : 0,
                bottom: revision.number == 1 ? null : 0,
                height: revision.number == 1 ? 30 : null,
                child: SizedBox(
                  width: 2,
                  child: ColoredBox(color: colors.outlineVariant),
                ),
              ),
            ListTile(
              contentPadding: const EdgeInsetsDirectional.only(
                start: 6,
                end: 8,
              ),
              titleAlignment: ListTileTitleAlignment.top,
              leading: CircleAvatar(
                radius: 18,
                backgroundColor: latest
                    ? colors.primary
                    : colors.surfaceContainerHighest,
                foregroundColor: latest
                    ? colors.onPrimary
                    : colors.onSurfaceVariant,
                child: Icon(icon, size: 19),
              ),
              title: Text('版本 ${revision.number}'),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(detail),
                  if (item.summary case final summary?)
                    Text(
                      summary,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  if (children[revision.id] case final branches?)
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final child in branches)
                          _branchLink(
                            child,
                            '转到「${child.name}」',
                            Icons.fork_right,
                          ),
                      ],
                    ),
                ],
              ),
              trailing: const Icon(Icons.chevron_right),
              enabled: !_busy,
              onTap: () => _openEdition(branch, revision),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final branch = _branch;
    final group = _showArchived
        ? BookWorkBranchState.archived
        : BookWorkBranchState.active;
    final listed = _branches.where((item) => item.state == group).toList();
    final sources = [
      if (!_showArchived && branch != null)
        for (final item in listed)
          if (item.id != branch.id && item.head != null) item,
    ];
    if (_merging && branch != null) {
      return widget.merge(
        branch,
        sources,
        () => setState(() => _merging = false),
        (updated) => _run(() => _refresh(updated)),
      );
    }
    return _workDialog(
      context,
      title: branch?.name ?? (_showArchived ? '已归档分支' : '全书分支'),
      busy: _busy,
      message: _message,
      content: LayoutBuilder(
        builder: (_, constraints) {
          if (branch == null) return _branchList(listed);
          final timeline = _timeline(branch, sources.isNotEmpty);
          if (constraints.maxWidth < 800) return timeline;
          return Row(
            children: [
              SizedBox(width: 294, child: _branchList(listed)),
              const VerticalDivider(width: 30),
              Expanded(child: timeline),
            ],
          );
        },
      ),
      actions: [
        if (branch == null && !_showArchived)
          TextButton(
            onPressed: _busy ? null : _create,
            child: const Text('新建空分支'),
          ),
        if (branch == null &&
            (_showArchived ||
                _branches.any(
                  (item) => item.state == BookWorkBranchState.archived,
                )))
          TextButton(
            onPressed: _busy
                ? null
                : () => setState(() => _showArchived = !_showArchived),
            child: Text(_showArchived ? '返回当前分支' : '已归档分支'),
          ),
        if (branch != null) ...[
          TextButton(
            onPressed: _busy ? null : () => _manage(branch),
            child: const Text('分支管理'),
          ),
          TextButton(
            onPressed: _busy ? null : _backToList,
            child: const Text('返回分支列表'),
          ),
        ],
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

Widget _workDialog(
  BuildContext context, {
  required String title,
  required Widget content,
  required List<Widget> actions,
  required bool busy,
  String? message,
}) => AlertDialog(
  constraints: const BoxConstraints(maxWidth: 1080),
  insetPadding: const EdgeInsets.all(12),
  titlePadding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
  actionsPadding: const EdgeInsets.fromLTRB(8, 4, 12, 8),
  title: Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
  content: SizedBox(
    width: 1048,
    height: (MediaQuery.sizeOf(context).height * .76).clamp(200, 720),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (busy && ModalRoute.isCurrentOf(context) == true)
          const LinearProgressIndicator(),
        if (message != null)
          Text(message, style: Theme.of(context).textTheme.bodyMedium),
        Expanded(child: content),
      ],
    ),
  ),
  actions: [Wrap(alignment: WrapAlignment.end, spacing: 4, children: actions)],
);

final class _WorkEditionDialog extends StatefulWidget {
  const _WorkEditionDialog({
    required this.title,
    required this.chapters,
    required this.baseOnly,
    required this.missingBase,
    required this.save,
    required this.read,
    required this.backup,
    required this.fillBase,
    required this.fork,
    required this.rollback,
    required this.showChapter,
    required this.showStory,
  });
  final String title;
  final List<BookWorkChapter> chapters;
  final Set<String> baseOnly;
  final int missingBase;
  final Future<int> Function(BookTextExportFormat, bool Function()) save;
  final Future<void> Function(BuildContext) read;
  final Future<void> Function(bool Function(), bool includeAllBranches)? backup;
  final Future<BookWorkBranch> Function()? fillBase;
  final Future<BookWorkBranch?> Function(BuildContext) fork;
  final Future<BookWorkBranch?> Function(BuildContext)? rollback;
  final Future<void> Function(BuildContext, BookWorkChapter) showChapter;
  final Future<BookWorkBranch?> Function(BuildContext)? showStory;

  @override
  State<_WorkEditionDialog> createState() => _WorkEditionDialogState();
}

final class _WorkEditionDialogState extends State<_WorkEditionDialog> {
  bool _busy = false;
  String? _message;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
    } on BookExportCancelled {
      return;
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      _feedback(error.message);
    } on BookExportCleanupFailure catch (error) {
      _feedback(error.message);
    } on BookExportInterrupted catch (error) {
      _feedback(error.message);
    } on Exception {
      _feedback('此分支版本暂不可用');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _feedback(String message) {
    if (mounted) setState(() => _message = message);
  }

  Future<void> _changeBranch(Future<BookWorkBranch?> Function() action) =>
      _run(() async {
        final updated = await action();
        if (mounted && updated != null) Navigator.pop(context, updated);
      });

  Future<void> _backup(
    Future<void> Function(bool Function(), bool) backup,
  ) async {
    final all = await showDialog<bool>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('备份作品包'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('全部分支'),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('仅当前分支'),
          ),
        ],
      ),
    );
    if (!mounted || all == null) return;
    await backup(() => mounted, all);
    _feedback('已保存作品包');
  }

  Widget _editionHeader(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (widget.missingBase > 0) Text('此版本有 ${widget.missingBase} 章尚未固定底本。'),
      Wrap(
        spacing: 8,
        children: [
          if (widget.fillBase case final fill?)
            TextButton(
              onPressed: _busy ? null : () => _changeBranch(fill),
              child: const Text('补齐已下载底本'),
            ),
          if (widget.backup case final backup?)
            TextButton(
              onPressed: _busy ? null : () => _run(() => _backup(backup)),
              child: const Text('备份作品包'),
            ),
          TextButton(
            onPressed: _busy
                ? null
                : () => _changeBranch(() => widget.fork(context)),
            child: const Text('从此版本新建分支'),
          ),
          if (widget.rollback case final rollback?)
            TextButton(
              onPressed: _busy
                  ? null
                  : () => _changeBranch(() => rollback(context)),
              child: const Text('回退到此版本'),
            ),
        ],
      ),
      const Divider(),
      Text(
        '累计变更 · ${widget.chapters.length} 章',
        style: Theme.of(context).textTheme.titleMedium,
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => _workDialog(
    context,
    title: widget.title,
    busy: _busy,
    message: _message,
    content: ListView.builder(
      itemCount: widget.chapters.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) return _editionHeader(context);
        final position = widget.chapters[index - 1];
        final baseOnly = widget.baseOnly.contains(position.chapter.id);
        return ListTile(
          leading: Icon(baseOnly ? Icons.bookmark_border : Icons.edit_outlined),
          title: Text(position.chapter.title),
          subtitle: Text(baseOnly ? '保留底本，调整设定' : '对照改写与原文'),
          trailing: const Icon(Icons.chevron_right),
          enabled: !_busy,
          onTap: () => _run(() => widget.showChapter(context, position)),
        );
      },
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      if (widget.showStory case final showStory?)
        TextButton(
          onPressed: _busy
              ? null
              : () => _changeBranch(() => showStory(context)),
          child: const Text('跨章设定与提纲'),
        ),
      FilledButton.tonal(
        onPressed: _busy
            ? null
            : () => _run(() async {
                final format = await chooseOfflineBookExportFormat(
                  context,
                  BookKind.text,
                  title: '另存选定版本',
                  description: '按目录组装全部章节。请先下载缺少的章节。',
                );
                if (!mounted || format == null) return;
                final count = await widget.save(format, () => mounted);
                _feedback('已保存 $count 章');
              }),
        child: const Text('另存为文件'),
      ),
      FilledButton(
        onPressed: _busy ? null : () => _run(() => widget.read(context)),
        child: const Text('阅读此版本'),
      ),
    ],
  );
}

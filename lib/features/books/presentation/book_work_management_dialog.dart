part of 'book_chapter_version_dialog.dart';

enum _WorkManagementAction { rename, archive, restore, remove }

Future<BookWorkBranch?> _rollbackWorkEdition(
  BuildContext context,
  BookChapterVariants variants,
  BookWorkBranch branch,
  BookWorkRevision edition,
  CancellationToken token,
  bool Function() allowed,
  Listenable accessChanges,
) async {
  final accepted = await showDialog<bool>(
    context: context,
    builder: (dialog) => _versionAccess(
      allowed,
      accessChanges,
      AlertDialog(
        title: Text('回退到版本 ${edition.number}？'),
        content: const Text('此操作会添加一个采用所选正文的新版本。已有版本仍可从历史打开。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('回退并生成新版本'),
          ),
        ],
      ),
    ),
  );
  if (accepted != true || !context.mounted || !allowed()) return null;
  return variants.rollbackWorkBranch(
    expected: branch,
    revision: edition.id,
    token: token,
  );
}

Future<BookWorkBranch?> _manageWorkBranch(
  BuildContext context,
  BookChapterVariants variants,
  BookWorkBranch branch,
  CancellationToken token,
  bool Function() allowed,
  Listenable accessChanges,
) async {
  final archived = branch.state == BookWorkBranchState.archived;
  final action = await showDialog<_WorkManagementAction>(
    context: context,
    builder: (dialog) => _versionAccess(
      allowed,
      accessChanges,
      SimpleDialog(
        title: Text(branch.name),
        children: [
          _workAction(dialog, _WorkManagementAction.rename, '重命名分支'),
          if (archived)
            _workAction(dialog, _WorkManagementAction.restore, '恢复分支')
          else
            _workAction(dialog, _WorkManagementAction.archive, '归档分支'),
          _workAction(dialog, _WorkManagementAction.remove, '删除分支'),
        ],
      ),
    ),
  );
  if (!context.mounted || !allowed() || action == null) return null;
  String? name;
  if (action == _WorkManagementAction.rename) {
    name = await chooseBookWorkBranchName(
      context,
      '重命名分支',
      allowed,
      accessChanges,
      initialName: branch.name,
    );
    if (name == null) return null;
  } else if (action == _WorkManagementAction.remove &&
      !await _confirmRemoveWorkBranch(
        context,
        branch.name,
        allowed,
        accessChanges,
      )) {
    return null;
  }
  if (!context.mounted || !allowed()) return null;
  return variants.updateWorkBranch(
    expected: branch,
    token: token,
    name: name,
    state: switch (action) {
      _WorkManagementAction.rename => null,
      _WorkManagementAction.archive => BookWorkBranchState.archived,
      _WorkManagementAction.restore => BookWorkBranchState.active,
      _WorkManagementAction.remove => BookWorkBranchState.removed,
    },
  );
}

SimpleDialogOption _workAction(
  BuildContext context,
  _WorkManagementAction action,
  String label,
) => SimpleDialogOption(
  onPressed: () => Navigator.pop(context, action),
  child: Text(label),
);

Future<bool> _confirmRemoveWorkBranch(
  BuildContext context,
  String name,
  bool Function() allowed,
  Listenable accessChanges,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialog) => _versionAccess(
        allowed,
        accessChanges,
        AlertDialog(
          title: Text('删除「$name」？'),
          content: const Text('此分支将从书架移除。其他分支引用的历史仍可从这些分支打开。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('删除分支'),
            ),
          ],
        ),
      ),
    ) ??
    false;

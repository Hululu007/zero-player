part of 'book_chapter_version_dialog.dart';

Future<bool> showBookWorkStageRedo(
  BuildContext context,
  BookWorkStageRedo review, {
  required Listenable changes,
  required bool Function() allowed,
}) async {
  bool canRead() {
    if (!allowed()) return false;
    try {
      review.checkAccess();
      return true;
    } on Exception {
      return false;
    }
  }

  if (!canRead()) return false;
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialog) => _versionAccess(
      canRead,
      changes,
      AlertDialog(
        title: const Text('核对阶段重做范围'),
        scrollable: true,
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('沿用 ${review.reused} 章 · 重做 ${review.affected} 章'),
              if (review.affected == 0)
                const Text('新增模型用量为 0。')
              else ...[
                Text(
                  '任务上限 ${review.budget.requests} 次 · '
                  '${review.budget.characters} 字符',
                ),
                const Text('每批发送前可核对实际请求及用量。'),
              ],
              const SizedBox(height: 12),
              for (final item in review.reasons.entries)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    '第 ${item.key} 章 · '
                    '${item.value.isEmpty ? '沿用已保存稿' : '重做'}',
                  ),
                  subtitle: item.value.isEmpty
                      ? null
                      : Text(item.value.join('\n')),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              if (canRead()) Navigator.pop(dialog, true);
            },
            child: Text(review.affected == 0 ? '沿用全部稿件' : '确认局部重做'),
          ),
        ],
      ),
    ),
  );
  return confirmed == true && canRead();
}

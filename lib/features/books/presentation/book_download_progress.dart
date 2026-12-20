import 'package:flutter/material.dart';

import '../data/book_download_coordinator.dart';

/// The task owns byte and chapter updates. Keep them local to this strip so
/// they never re-filter the catalogue or re-build other books' plan summaries.
final class BookDownloadProgress extends StatelessWidget {
  const BookDownloadProgress({
    super.key,
    required this.task,
    this.controls = true,
    this.showPause = false,
  });

  final BookDownloadTask task;
  final bool controls, showPause;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: task,
    builder: (context, _) {
      final working = task.status == BookDownloadStatus.running;
      final pausing = task.token.isCancelled;
      final switchable = controls && task.canSwitchToChapters;
      final status = !working
          ? '正在更新下载记录…'
          : pausing
          ? '正在暂停下载…'
          : task.preparation;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LinearProgressIndicator(
            value: task.total > 0 ? task.finished / task.total : null,
          ),
          const SizedBox(height: 4),
          if (status != null) Text(status),
          if (working && !pausing) ...[
            if (task.rateLimitedUntil case final until?)
              Text(
                '书源限制请求频率，预计 ${until.hour.toString().padLeft(2, '0')}:${until.minute.toString().padLeft(2, '0')}:${until.second.toString().padLeft(2, '0')} 自动继续',
              ),
            if (task.total > 0)
              Text(
                '下载进度 ${task.finished}/${task.total} · 本次已保存 ${task.savedChapterIds.length} 章'
                '${task.failedChapters.isEmpty ? '' : ' · 失败 ${task.failedChapters.length} 章'}'
                '${task.blockedChapters.isEmpty ? '' : ' · 过滤 ${task.blockedChapters.length} 章'}',
              ),
            if (task.aggregationProgress case final progress?) Text(progress),
            if (task.aggregationNotice case final notice?) Text(notice),
            if (switchable || showPause && controls)
              Wrap(
                spacing: 4,
                children: [
                  if (switchable)
                    TextButton(
                      onPressed: task.switchToChapters,
                      child: const Text('改为逐章下载'),
                    ),
                  if (showPause && controls)
                    TextButton(
                      onPressed: task.pause,
                      child: const Text('暂停下载'),
                    ),
                ],
              ),
            if (switchable)
              Text(
                '切换后保留已保存的章节，本次只逐章补缺。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ],
        ],
      );
    },
  );
}

import 'package:flutter/material.dart';

import '../application/book_translation_tasks.dart';
import '../domain/book.dart';

Future<BookTranslationTask?> selectBookTranslationTask(
  BuildContext context, {
  required List<BookTranslationTask> tasks,
  required List<BookChapter> chapters,
  required Map<String, String> providers,
  required bool Function() allowed,
  required Listenable changes,
}) {
  final titles = {for (final chapter in chapters) chapter.id: chapter.title};
  return showDialog<BookTranslationTask>(
    context: context,
    builder: (dialog) => ListenableBuilder(
      listenable: changes,
      builder: (context, _) {
        if (!allowed()) {
          final route = ModalRoute.of(context);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (route != null && route.isActive) {
              route.navigator?.removeRoute(route);
            }
          });
          return const SizedBox.shrink();
        }
        return AlertDialog(
          title: const Text('翻译任务'),
          content: tasks.isEmpty
              ? const Text('本书还没有翻译任务')
              : SizedBox(
                  width: 520,
                  height: (MediaQuery.sizeOf(context).height * .45).clamp(
                    120,
                    420,
                  ),
                  child: ListView.separated(
                    itemCount: tasks.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, index) {
                      final task = tasks[index];
                      final time = task.updated <= 8640000000000000
                          ? DateTime.fromMillisecondsSinceEpoch(task.updated)
                          : null;
                      final labels = MaterialLocalizations.of(context);
                      final title = task.whole
                          ? '整书翻译'
                          : titles[task.chapterId];
                      final provider = providers[task.providerId];
                      final details = [
                        if (task.sourceLanguage case final source?)
                          '$source → ${task.language}'
                        else
                          task.language,
                        provider ?? '原服务暂不可用',
                        task.completed
                            ? '已完成'
                            : '已记录 ${task.completedChapters} / ${task.chapterCount} 章',
                        if (time != null)
                          '${labels.formatShortDate(time)} ${labels.formatTimeOfDay(TimeOfDay.fromDateTime(time))}',
                      ];
                      return ListTile(
                        title: Text(title ?? '原章节暂不可用'),
                        subtitle: Text(details.join(' · ')),
                        enabled: provider != null && title != null,
                        trailing: provider != null && title != null
                            ? const Icon(Icons.chevron_right)
                            : null,
                        onTap: provider != null && title != null && allowed()
                            ? () => Navigator.pop(dialog, task)
                            : null,
                      );
                    },
                  ),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
}

Future<void> showMissingTranslationChapters(
  BuildContext context,
  List<BookChapter> chapters, {
  required bool Function() allowed,
  required Listenable changes,
  String returnLabel = '返回阅读',
}) async {
  await _showTranslationChapters(
    context,
    title: '先下载缺失章节',
    chapters: chapters,
    allowed: allowed,
    changes: changes,
    selectable: false,
    returnLabel: returnLabel,
  );
}

Future<int?> selectCompletedTranslationChapter(
  BuildContext context, {
  required List<BookChapter> chapters,
  required bool Function() allowed,
  required Listenable changes,
}) => _showTranslationChapters(
  context,
  title: '已完成章节',
  chapters: chapters,
  allowed: allowed,
  changes: changes,
  selectable: true,
);

Future<int?> _showTranslationChapters(
  BuildContext context, {
  required String title,
  required List<BookChapter> chapters,
  required bool Function() allowed,
  required Listenable changes,
  required bool selectable,
  String returnLabel = '关闭',
}) => showDialog<int>(
  context: context,
  builder: (_) => ListenableBuilder(
    listenable: changes,
    builder: (context, _) {
      if (!allowed()) {
        final route = ModalRoute.of(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route != null && route.isActive) {
            route.navigator?.removeRoute(route);
          }
        });
        return const SizedBox.shrink();
      }
      return AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 520,
          height: (MediaQuery.sizeOf(context).height * .45).clamp(120, 420),
          child: ListView.builder(
            itemCount: chapters.length,
            itemBuilder: (_, index) => ListTile(
              title: Text(chapters[index].title),
              onTap: selectable && allowed()
                  ? () => Navigator.pop(context, index)
                  : null,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(returnLabel),
          ),
        ],
      );
    },
  ),
);

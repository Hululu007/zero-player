import 'package:flutter/material.dart';

import '../../books/domain/book.dart';
import '../application/settings_controller.dart';
import '../domain/book_parallelism.dart';
import '../domain/task_pool.dart';

const _readingGroups = [
  TaskGroup.reading,
  TaskGroup.comics,
  TaskGroup.audiobooks,
];

Future<void> showBookParallelism(
  BuildContext context,
  SettingsController settings, {
  BookKind? kind,
}) => showTaskParallelism(context, settings, switch (kind) {
  BookKind.comic => TaskGroup.comics,
  BookKind.audio => TaskGroup.audiobooks,
  _ => TaskGroup.reading,
}, chooseBook: true);

Iterable<PoolOption> optionsFor(TaskGroup group) => <PoolOption>[
  ...BookPool.values,
  ...TaskPool.values,
].where((pool) => pool.group == group);

Widget parallelismEntry(
  BuildContext context,
  SettingsController settings,
  TaskGroup group,
) {
  final entries = optionsFor(group);
  final summary = group == TaskGroup.shared
      ? '阅读同站请求、订阅同步和通用海报'
      : entries.take(3).map((option) => option.label).join('、');
  return ListTile(
    key: ValueKey(group),
    leading: const Icon(Icons.tune),
    title: Text(group == TaskGroup.shared ? group.label : '${group.label}并发设置'),
    subtitle: Text(
      entries.length > 3 ? '$summary 等共 ${entries.length} 项' : summary,
    ),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => showTaskParallelism(context, settings, group),
  );
}

Future<void> showTaskParallelism(
  BuildContext context,
  SettingsController settings,
  TaskGroup initial, {
  bool chooseBook = false,
}) async {
  var group = initial;
  final draft = <PoolOption, int>{};
  final current = settings.value;
  int read(PoolOption option) => option is BookPool
      ? current.bookParallelism[option]
      : current.limit(option as TaskPool);
  final save = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, update) => AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        title: chooseBook
            ? DropdownButton<TaskGroup>(
                isExpanded: true,
                value: group,
                items: [
                  for (final item in _readingGroups)
                    DropdownMenuItem(
                      value: item,
                      child: Text('${item.label}并发设置'),
                    ),
                ],
                onChanged: (item) {
                  if (item != null) update(() => group = item);
                },
              )
            : Text(
                group == TaskGroup.shared ? group.label : '${group.label}并发设置',
              ),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(switch (group) {
                TaskGroup.cinema => '每项为一批任务的并发上限。开启多源并发下载后，才会同时下载多集。',
                TaskGroup.shared => '同站请求上限由三个阅读模块共用。通用海报不包含出版图书封面。',
                TaskGroup.publications ||
                TaskGroup.cloud => '仅支持分段传输的文件会同时下载多个分段。实际连接数还受站点限制。',
                TaskGroup.live ||
                TaskGroup.radio => '手动测活默认使用这里的数量，也可以在检测前临时调整。',
                _ => '各项表示同时处理的最大数量。保存后，新任务按这里的设置运行。',
              }),
              if (_readingGroups.contains(group))
                Text(
                  '三个阅读模块合计每站最多 ${current.bookParallelism[BookPool.origin]} 个请求，可在「网络与存储 → 分模块并发设置 → 共用并发限制」调整。',
                ),
              const Divider(),
              for (final pool in optionsFor(group))
                Row(
                  children: [
                    Expanded(child: Text(pool.label)),
                    Semantics(
                      label: pool.label,
                      child: DropdownButton<int>(
                        key: pool is BookPool
                            ? ValueKey(pool)
                            : ValueKey(pool as TaskPool),
                        value: draft[pool] ?? read(pool),
                        items: [
                          for (var n = 1; n <= pool.maximum; n++)
                            DropdownMenuItem(value: n, child: Text('$n')),
                        ],
                        onChanged: (v) => update(() => draft[pool] = v!),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => update(() {
              for (final pool in optionsFor(group)) {
                draft[pool] = pool.initial;
              }
            }),
            child: const Text('恢复默认'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('保存'),
          ),
        ],
      ),
    ),
  );
  if (save != true || !context.mounted || draft.isEmpty) return;
  final changes = <String, Object>{};
  final books = <String, int>{};
  for (final entry in draft.entries) {
    final option = entry.key;
    if (option is BookPool) {
      books[option.name] = entry.value;
    } else {
      changes[(option as TaskPool).name] = entry.value;
    }
  }
  if (books.isNotEmpty) {
    changes['bookParallelism'] = {
      ...settings.value.bookParallelism.toJson(),
      ...books,
    };
  }
  try {
    await settings.update(changes);
  } on Exception {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('未能保存并发设置')));
    }
  }
}

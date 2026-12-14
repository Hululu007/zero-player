import '../../../core/platform/video_files.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:path/path.dart' as p;
import '../../../app/app_services.dart';
import '../../../app/widgets.dart';
import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/protected_book_export.dart';
import '../../../media/export/media_exporter.dart';
import '../../catalog/domain/catalog_item.dart';
import '../../playback/application/playback_controller.dart';
import '../domain/download_task.dart';
import '../../supervision/data/content_records.dart';

final class DownloadsPage extends StatefulWidget {
  const DownloadsPage({super.key, required this.services});
  final AppServices services;
  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

final class _DownloadsPageState extends State<DownloadsPage> {
  late Future<List<DownloadTask>> future;
  late final StreamSubscription<void> changes;
  Timer? _reloadTimer;
  @override
  void initState() {
    super.initState();
    _load();
    widget.services.contentPolicy.addListener(_policyChanged);
    changes = widget.services.downloads.changes.listen((_) {
      _reloadTimer ??= Timer(const Duration(milliseconds: 250), () {
        _reloadTimer = null;
        if (mounted) setState(_load);
      });
    });
  }

  void _policyChanged() {
    if (mounted) setState(_load);
  }

  void _load() {
    future = widget.services.downloads.all();
  }

  @override
  void dispose() {
    widget.services.contentPolicy.removeListener(_policyChanged);
    changes.cancel();
    _reloadTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LoadView(
    future: future,
    builder: (tasks) => tasks.isEmpty
        ? const EmptyState('还没有离线任务', '在影片详情点击“下载选集”，批量选择要保存的剧集')
        : ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Padding(
                padding: EdgeInsets.only(bottom: 16),
                child: Text('Android 下载在前台执行。暂停、退出或断网后，已完成分片会保留。'),
              ),
              for (final task in tasks) _task(task),
            ],
          ),
  );
  Widget _task(DownloadTask task) {
    final allowed = widget.services.downloads.allowed(task);
    return Card(
      key: ValueKey(task.id),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              allowed ? task.title : '受限或无法校验的离线任务',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              '${_status(task.status)} · ${(task.bytes / 1048576).toStringAsFixed(1)} MiB · ${task.completed}${task.total > 0 ? ' / ${task.total}' : ''} 项',
            ),
            if (allowed) _outputLocation(task),
            if (!allowed) const Text('内容策略限制访问此任务，可删除以释放缓存空间。'),
            if (allowed && task.error != null) Text(task.error!),
            if (task.status == DownloadStatus.running ||
                task.status == DownloadStatus.saving)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: LinearProgressIndicator(
                  value: task.status == DownloadStatus.running && task.total > 0
                      ? (task.completed / task.total).clamp(0.0, 1.0)
                      : null,
                ),
              ),
            _taskActions(task, allowed),
          ],
        ),
      ),
    );
  }

  Widget _taskActions(DownloadTask task, bool allowed) => Wrap(
    spacing: 8,
    children: [
      if (allowed && task.localPath != null) ...[
        FilledButton.icon(
          onPressed: () => _play(task),
          icon: const Icon(Icons.play_arrow),
          label: const Text('离线播放'),
        ),
        OutlinedButton(
          onPressed: () => _export(task, ExportFormat.mp4),
          child: const Text('导出 MP4'),
        ),
        OutlinedButton(
          onPressed: () => _export(task, ExportFormat.ts),
          child: const Text('导出 TS'),
        ),
      ],
      if (allowed &&
          task.status == DownloadStatus.complete &&
          task.localPath?.endsWith('.m3u8') == true)
        OutlinedButton(
          onPressed: () async {
            if (await confirm(
                  context,
                  '重新校验离线视频',
                  '将联网校验清单并补下分片，旧版下载可能需要重新获取整集。校验期间暂时无法离线播放。',
                ) &&
                mounted) {
              await perform(
                context,
                () => widget.services.downloadScheduler.recheckHls(task.id),
              );
            }
          },
          child: const Text('校验并补下'),
        ),
      if (task.status == DownloadStatus.running ||
          task.status == DownloadStatus.queued ||
          task.status == DownloadStatus.pendingSave ||
          task.status == DownloadStatus.saving)
        OutlinedButton(
          onPressed: () => perform(
            context,
            () => widget.services.downloadScheduler.pause(task.id),
          ),
          child: const Text('暂停'),
        )
      else if (allowed && task.status != DownloadStatus.complete)
        OutlinedButton(
          onPressed: () => perform(
            context,
            () => widget.services.downloadScheduler.resume(task.id),
          ),
          child: const Text('继续 / 重试'),
        ),
      if (allowed &&
          task.status != DownloadStatus.running &&
          task.status != DownloadStatus.queued &&
          task.status != DownloadStatus.pendingSave &&
          task.status != DownloadStatus.saving)
        OutlinedButton.icon(
          icon: const Icon(Icons.folder_open),
          label: const Text('保存到指定目录'),
          onPressed: () => perform(context, () async {
            final destination = await VideoFiles.chooseDirectory();
            if (destination == null) return;
            await widget.services.downloads.setOutput(task.id, destination);
            await widget.services.downloadScheduler.resume(task.id);
          }),
        ),
      TextButton(
        onPressed: () async {
          if (await confirm(context, '删除离线任务', '删除此任务及应用缓存？已保存到所选目录的视频会保留。') &&
              mounted) {
            await perform(
              context,
              () => widget.services.downloadScheduler.remove(task.id),
            );
          }
        },
        child: const Text('删除'),
      ),
    ],
  );

  Widget _outputLocation(DownloadTask task) => FutureBuilder<String?>(
    future: widget.services.downloads.output(task.id, saved: true),
    builder: (_, snapshot) => FutureBuilder<String?>(
      future: widget.services.downloads.output(task.id),
      builder: (_, destination) => SelectableText(
        snapshot.data != null
            ? '已保存：${snapshot.data}'
            : '保存位置：${destination.data ?? '应用离线库'}',
      ),
    ),
  );

  String _status(DownloadStatus value) => switch (value) {
    DownloadStatus.queued => '排队中',
    DownloadStatus.running => '下载中',
    DownloadStatus.pendingSave => '缓存已完成，等待保存',
    DownloadStatus.saving => '正在保存',
    DownloadStatus.paused => '已暂停',
    DownloadStatus.failed => '失败，可恢复',
    DownloadStatus.complete => '已完成',
  };
  Future<void> _play(DownloadTask task) => perform(context, () async {
    widget.services.downloads.requireAllowed(task);
    if (!await File('${task.directory}/${task.localPath}').exists()) {
      await widget.services.downloadScheduler.resume(task.id);
      if (mounted) message(context, '离线文件已缺失，已重新加入下载');
      return;
    }
    final sourceId = task.row['source_id'] as String;
    final remoteId = task.row['remote_id'] as String;
    final line = task.row['line_name'] as String;
    final episode = task.row['episode_label'] as String;
    final saved = await widget.services.history.episodeEntry(
      sourceId,
      remoteId,
      line,
      episode,
      episodeKey: task.episodeKey,
    );
    final item = recordedItem(task.row);
    final session = await widget.services.offline.open(
      task.id,
      Directory(task.directory),
      task.localPath!,
    );
    if (!mounted) {
      session.close();
      return;
    }
    context.push(
      '/player',
      extra: PlaybackRequest(
        CatalogItem(
          sourceId: sourceId,
          id: remoteId,
          title: item?.title ?? task.title,
          category: item?.category ?? '',
          tags: item?.tags ?? '',
          description: item?.description ?? '',
          lines: [
            PlayLine(line, [
              Episode(episode, session.uri, savedKey: task.episodeKey),
            ]),
          ],
        ),
        position: saved?.position ?? Duration.zero,
        offline: session,
        mediaKind: PlaybackMediaKind.downloaded,
      ),
    );
  });
  Future<void> _export(
    DownloadTask task,
    ExportFormat format,
  ) => perform(context, () async {
    final token = CancellationToken();
    widget.services.downloads.requireAllowed(task);
    final session = await widget.services.offline.open(
      task.id,
      Directory(task.directory),
      task.localPath!,
    );
    final file = File(
      p.join(
        widget.services.root.path,
        'export-${DateTime.now().microsecondsSinceEpoch}.${format.name}',
      ),
    );
    if (!mounted) {
      session.close();
      return;
    }
    final navigator = Navigator.of(context, rootNavigator: true);
    final dialogRoute = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) {
        return PopScope(
          canPop: false,
          child: AlertDialog(
            title: const Text('正在导出媒体'),
            content: const Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                LinearProgressIndicator(),
                SizedBox(height: 16),
                Text('重封装完成并验证后，选择保存位置'),
              ],
            ),
            actions: [
              TextButton(onPressed: token.cancel, child: const Text('取消导出')),
            ],
          ),
        );
      },
    );
    unawaited(navigator.push(dialogRoute));
    void closeDialog() {
      if (dialogRoute.isActive) navigator.removeRoute(dialogRoute);
    }

    void cancelRestricted() {
      if (!widget.services.downloads.allowed(task)) {
        token.cancel();
        session.close();
      }
    }

    widget.services.contentPolicy.addListener(cancelRestricted);
    try {
      widget.services.downloads.requireAllowed(task);
      await widget.services.exporter.export(
        session.uri,
        file.path,
        format,
        cancellation: token,
      );
      token.check();
      widget.services.downloads.requireAllowed(task);
      closeDialog();
      await ProtectedBookExport().saveFile(
        file,
        '${task.title.replaceAll(RegExp(r'[<>:"/\\|?*]'), '_')}.${format.name}',
        format == ExportFormat.mp4 ? 'video/mp4' : 'video/mp2t',
        cancellation: token,
        validate: () => widget.services.downloads.requireAllowed(task),
      );
    } on RequestCancelled {
      if (mounted) message(context, '导出已取消');
    } finally {
      widget.services.contentPolicy.removeListener(cancelRestricted);
      closeDialog();
      session.close();
      if (await file.exists()) await file.delete();
    }
  });
}

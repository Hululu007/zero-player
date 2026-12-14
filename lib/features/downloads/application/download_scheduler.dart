import '../../../media/export/media_exporter.dart';
import 'download_output.dart';
import 'dart:async';
import 'dart:io';
import '../../supervision/domain/supervision_rules.dart';
import 'package:path/path.dart' as p;
import '../../../core/network/cancellation_token.dart';
import '../../../core/network/media_http_client.dart';
import '../../../media/cache/segment_fetcher.dart';
import '../../../media/gateway/offline_server.dart';
import '../../settings/application/settings_controller.dart';
import '../data/download_repository.dart';
import '../domain/download_task.dart';
import '../domain/download_location.dart';
import 'download_failover.dart';
import 'download_quota.dart';
import 'download_transfer.dart';

final class DownloadScheduler {
  DownloadScheduler(
    this.repository,
    this.fetcher,
    this.http,
    this.offline,
    this.settings, {
    this.isMetered,
    required this.validateMp4,
    this.resolve,
    this.failover,
    this.exporter,
  }) {
    repository.policy?.addListener(_policyChanged);
  }
  final Future<void> Function(File, CancellationToken) validateMp4;
  final Future<bool> Function()? isMetered;
  final Future<DownloadTask> Function(DownloadTask, CancellationToken)? resolve;
  final DownloadFailover? failover;
  final MediaExporter? exporter;
  final DownloadRepository repository;
  final SegmentFetcher fetcher;
  final MediaHttpClient http;
  final OfflineServer offline;
  final SettingsController settings;
  final _tokens = <String, CancellationToken>{};
  final _activeTasks = <String, DownloadTask>{};
  final _jobs = <String, Future<void>>{};
  final _controls = <String, Future<void>>{};
  final _activeSources = <String, String>{};
  final _quota = DownloadQuota();
  Future<void>? _draining;
  Future<void>? _moduleSuspension;
  bool _closed = false;
  bool _pendingKick = false;
  Completer<void>? _wake;
  bool foreground = true;
  final _lifecyclePaused = <String>{};

  void _policyChanged() {
    for (final entry in _tokens.entries) {
      final task = _activeTasks[entry.key];
      if (task == null || !repository.allowed(task)) entry.value.cancel();
    }
    kick();
  }

  Future<void> initialize() async {
    await repository.recover();
    await repository.cleanupPending(unpin: fetcher.store.unpin);
    if (settings.value.cinemaEnabled) {
      kick();
    } else {
      await suspendModule();
    }
  }

  Future<void> suspendModule() {
    _lifecyclePaused.clear();
    for (final token in _tokens.values) {
      token.cancel();
    }
    return _moduleSuspension ??= _pauseModuleTasks().whenComplete(() {
      _moduleSuspension = null;
      kick();
    });
  }

  Future<void> _pauseModuleTasks() async {
    await _draining;
    await repository.pauseModuleTasks();
  }

  Future<void> recheckHls(String id) => _control(id, () async {
    await _moduleSuspension;
    await _jobs[id];
    if (_closed || !settings.value.cinemaEnabled) return;
    final task = await repository.find(id);
    if (task == null ||
        task.status != DownloadStatus.complete ||
        task.localPath?.endsWith('.m3u8') != true) {
      return;
    }
    repository.requireAllowed(task);
    await repository.requeueHls(id);
    kick();
  });

  Future<void> resume(String id) => _control(id, () => _resume(id));

  Future<void> _resume(String id, {bool lifecycle = false}) async {
    if (lifecycle && (!foreground || !_lifecyclePaused.contains(id))) return;
    _lifecyclePaused.remove(id);
    if (_closed || !settings.value.cinemaEnabled) return;
    await _moduleSuspension;
    final token = _tokens[id];
    if (token != null && !token.isCancelled) return;
    await _jobs[id];
    if (_closed || !settings.value.cinemaEnabled) return;
    var task = await repository.find(id);
    if (task == null) return;
    repository.requireAllowed(task);
    if (task.localPath != null &&
        !await File(p.join(task.directory, task.localPath!)).exists()) {
      await repository.resetMissingOutput(id);
      task = (await repository.find(id))!;
    }
    if (!settings.value.cinemaEnabled) return;
    await repository.status(
      id,
      task.localPath != null && await repository.output(id) != null
          ? DownloadStatus.pendingSave
          : DownloadStatus.queued,
    );
    kick();
  }

  Future<void> pause(String id) => _control(id, () {
    _lifecyclePaused.remove(id);
    return _pause(id);
  });

  Future<void> _pause(String id) async {
    _tokens[id]?.cancel();
    await repository.status(id, DownloadStatus.paused);
    await _jobs[id];
  }

  Future<void> _control(String id, Future<void> Function() action) {
    final previous = _controls[id] ?? Future<void>.value();
    final result = previous.then((_) => action());
    final settled = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    _controls[id] = settled;
    unawaited(
      settled.then((_) {
        if (identical(_controls[id], settled)) _controls.remove(id);
      }),
    );
    return result;
  }

  void kick() {
    if (_closed || !settings.value.cinemaEnabled || _moduleSuspension != null) {
      return;
    }
    if (_draining != null) {
      _pendingKick = true;
      _wake?.complete();
      _wake = null;
      return;
    }
    _pendingKick = false;
    _draining = _drain().whenComplete(() {
      _draining = null;
      if (_pendingKick && !_closed) kick();
    });
    // Errors in an individual job are recorded on the task, rather than leaked
    // from a fire-and-forget UI action.
    unawaited(_draining!.catchError((Object _) {}));
  }

  Future<void> setForeground(bool value) async {
    foreground = value;
    if (!value && Platform.isAndroid) {
      for (final id in _tokens.keys.toList()) {
        await _control(id, () async {
          if (foreground || !_tokens.containsKey(id)) return;
          _lifecyclePaused.add(id);
          await _pause(id);
        });
      }
    } else {
      for (final id in _lifecyclePaused.toList()) {
        if (!foreground || _closed) break;
        await _control(id, () => _resume(id, lifecycle: true));
      }
      kick();
    }
  }

  bool get _canStart =>
      !_closed &&
      settings.value.cinemaEnabled &&
      _moduleSuspension == null &&
      (foreground || !Platform.isAndroid);

  Future<void> _drain() async {
    final initial = await repository.all();
    final usage = <String, int>{};
    final pins = await fetcher.store.pinnedResourcesFor({
      for (final task in initial) task.id,
    });
    for (final task in initial) {
      final pinned = pins[task.id]!;
      final bytes = pinned.values.fold(0, (sum, value) => sum + value);
      usage[task.id] = bytes > task.bytes ? bytes : task.bytes;
    }
    _quota.initialize(usage);
    while (_canStart) {
      _pendingKick = false;
      final all = await repository.all();
      final limit = settings.value.multiSourceDownload
          ? settings.value.downloadConcurrency
          : 1;
      for (final task in all.reversed) {
        if (_jobs.length >= limit || !_canStart) break;
        if ((task.status != DownloadStatus.queued &&
                task.status != DownloadStatus.pendingSave) ||
            _jobs.containsKey(task.id)) {
          continue;
        }
        final job = _run(task);
        _jobs[task.id] = job.whenComplete(() {
          _jobs.remove(task.id);
        });
      }
      if (_jobs.isEmpty) break;
      if (_pendingKick) continue;
      final wake = _wake = Completer<void>();
      try {
        await Future.any([..._jobs.values, wake.future]);
      } finally {
        _wake = null;
      }
    }
    await Future.wait(_jobs.values.toList());
  }

  Future<void> _run(DownloadTask task) async {
    _activeTasks[task.id] = task;
    final token = CancellationToken();
    _tokens[task.id] = token;
    final sourceId = task.row['source_id'] as String? ?? '';
    final distribute =
        settings.value.multiSourceDownload &&
        _activeSources.containsValue(sourceId);
    _activeSources[task.id] = sourceId;
    try {
      final current = await repository.find(task.id);
      if (current == null ||
          (current.status != DownloadStatus.queued &&
              current.status != DownloadStatus.pendingSave) ||
          token.isCancelled) {
        return;
      }
      repository.requireAllowed(task);
      if (task.localPath == null) {
        await repository.status(task.id, DownloadStatus.running);
      }
      if (task.localPath == null &&
          !settings.value.allowMetered &&
          (await isMetered?.call() ?? false)) {
        await repository.status(
          task.id,
          DownloadStatus.paused,
          error: '当前为计费网络，请在设置中允许下载',
        );
        return;
      }
      token.check();
      if (distribute && task.localPath == null && failover != null) {
        final alternative = await failover!.find(
          task,
          token,
          _activeSources.values.toSet(),
          timeout: const Duration(seconds: 3),
        );
        if (alternative != null) task = await _switch(task, alternative, token);
      }
      // Saving a completed cache can be retried without downloading again.
      if (task.localPath == null) await _attempt(task, token);
      token.check();
      final completed = await repository.find(task.id);
      if (completed?.localPath != null &&
          exporter == null &&
          await repository.output(task.id) != null &&
          await repository.output(task.id, saved: true) == null) {
        throw StateError('无法保存到所选目录');
      }
      if (completed != null &&
          completed.localPath != null &&
          exporter != null &&
          await repository.output(task.id) != null &&
          await repository.output(task.id, saved: true) == null) {
        await saveDownloadOutput(
          completed,
          repository,
          offline,
          exporter!,
          token,
        );
      } else if (completed?.localPath != null) {
        token.check();
        await repository.complete(task.id, completed!.localPath!);
      }
    } catch (error) {
      final message = error is FormatException
          ? error.message
          : error is FileSystemException
          ? error.message
          : '下载失败，未找到可用的同作品同集来源；可手动重试';
      await repository.status(
        task.id,
        token.isCancelled ? DownloadStatus.paused : DownloadStatus.failed,
        error: !repository.allowed(_activeTasks[task.id] ?? task)
            ? '内容策略已限制此任务，可删除以释放空间'
            : token.isCancelled
            ? null
            : message,
      );
    } finally {
      _tokens.remove(task.id);
      _activeTasks.remove(task.id);
      _activeSources.remove(task.id);
    }
  }

  Future<void> _attempt(DownloadTask task, CancellationToken token) async {
    final tried = <String>{};
    for (var attempt = 0; attempt < 4; attempt++) {
      tried.add(task.row['source_id'] as String? ?? '');
      try {
        if (attempt == 0 && resolve != null) task = await resolve!(task, token);
        _activeTasks[task.id] = task;
        token.check();
        repository.requireAllowed(task);
        await repository.status(task.id, DownloadStatus.running);
        final limit = settings.value.downloadMiB * 1024 * 1024;
        await transferDownload(
          task: task,
          token: token,
          repository: repository,
          fetcher: fetcher,
          http: http,
          limit: limit,
          reserve: (bytes) => _quota.reserve(
            task.id,
            bytes,
            settings.value.downloadMiB * 1024 * 1024,
          ),
          validate: validateMp4,
        );
        final completed = await repository.find(task.id);
        if (completed != null) _quota.settle(task.id, completed.bytes);
        return;
      } catch (error) {
        token.check();
        if (error is ContentBlocked ||
            error is FileSystemException ||
            !settings.value.autoDownloadFallback ||
            failover == null ||
            attempt == 3) {
          rethrow;
        }
        await repository.status(
          task.id,
          DownloadStatus.running,
          error: '当前来源中断，正在寻找同作品同集的其他源',
        );
        final alternative = await failover!.find(task, token, tried);
        if (alternative == null) rethrow;
        task = await _switch(task, alternative, token);
      }
    }
  }

  Future<DownloadTask> _switch(
    DownloadTask task,
    DownloadLocation location,
    CancellationToken token,
  ) async {
    token.check();
    if (!repository.ownsPath(task.directory)) {
      throw const FileSystemException('下载路径无效');
    }
    final next = Directory(
      p.join(
        repository.root.path,
        '${task.id}-${DateTime.now().microsecondsSinceEpoch}',
      ),
    );
    try {
      await next.create(recursive: true);
      token.check();
      await repository.switchLocation(task.id, location, next.path);
    } catch (_) {
      await _cleanupDirectory(next);
      rethrow;
    }
    // The persisted location is now authoritative, including after a crash.
    _quota.release(task.id);
    _activeSources[task.id] = location.item.sourceId;
    // Each source owns an independent attempt directory; no cross-source append.
    await fetcher.store.unpin(task.id);
    await _cleanupDirectory(Directory(task.directory));
    final switched = (await repository.find(task.id))!;
    _activeTasks[task.id] = switched;
    repository.requireAllowed(switched);
    return switched;
  }

  Future<void> _cleanupDirectory(Directory directory) async {
    if (!repository.ownsPath(directory.path)) throw StateError('任务路径不属于下载目录');
    try {
      if (await directory.exists()) await directory.delete(recursive: true);
    } on FileSystemException {
      await repository.deferCleanup(directory.path);
    }
  }

  Future<void> remove(String id) => _control(id, () async {
    _lifecyclePaused.remove(id);
    if (offline.isPlaying(id)) throw StateError('请先停止此任务的离线播放或导出');
    if (_tokens.containsKey(id)) {
      await _pause(id);
    }
    if (offline.isPlaying(id)) throw StateError('请先停止此任务的离线播放或导出');
    final task = await repository.find(id);
    if (task == null) return;
    if (!repository.ownsPath(task.directory)) throw StateError('任务路径不属于下载目录');
    await repository.remove(id);
    await fetcher.store.unpin(id);
    await repository.finishUnpin(id);
    await _cleanupDirectory(Directory(task.directory));
    _quota.release(id);
  });

  Future<void> close() async {
    repository.policy?.removeListener(_policyChanged);
    _closed = true;
    for (final token in _tokens.values) {
      token.cancel();
    }
    await _draining;
    await _moduleSuspension;
    await Future.wait(_controls.values.toList());
  }
}

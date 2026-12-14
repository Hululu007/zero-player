import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import '../../../core/diagnostics/performance_counters.dart';
import '../../../core/network/cancellation_token.dart';
import '../../../core/network/header_policy.dart';
import '../../../core/network/media_http_client.dart';
import '../../../core/persistence/app_database.dart';
import '../../../media/cache/segment_fetcher.dart';
import '../../../media/gateway/offline_server.dart';
import '../../downloads/application/hls_download.dart';
import '../../settings/domain/task_pool.dart';
import '../../downloads/application/mp4_download.dart';
import '../../sources/domain/video_source.dart';
import '../data/music_repository.dart';
import '../domain/music_track.dart';

final class MusicDownload {
  const MusicDownload(
    this.track,
    this.status,
    this.bytes, {
    this.entry,
    this.error,
  });
  final MusicTrack track;
  final String status;
  final int bytes;
  final String? entry, error;
}

final class _MusicDownloadJob {
  _MusicDownloadJob(this.track);

  final MusicTrack track;
  final token = CancellationToken();
  late final Future<void> queued;
  Completer<void>? active;
  MusicTrack? media;
}

final class MusicDownloads extends ChangeNotifier {
  MusicDownloads(
    this.db,
    this.root,
    this.repository,
    this.http,
    this.fetcher,
    this.offline, {
    required this.validate,
    this.resolve,
    this.moduleAccess,
    this.maxBytes = 128 * 1024 * 1024,
    this.totalBytes = 1024 * 1024 * 1024,
  }) {
    repository.policy?.addListener(_policyChanged);
  }
  final AppDatabase db;
  final Directory root;
  final MusicRepository repository;
  final MediaHttpClient http;
  final SegmentFetcher fetcher;
  final OfflineServer offline;
  final Future<void> Function(File, CancellationToken) validate;
  final Future<MusicTrack> Function(MusicTrack, CancellationToken)? resolve;
  final CancellationToken Function()? moduleAccess;
  Future<void> get idle => _idle?.future ?? Future.value();
  final int maxBytes, totalBytes;
  List<MusicDownload> _items = [];
  List<MusicDownload> get items => _items;
  set items(List<MusicDownload> value) {
    _items = List.unmodifiable(value);
    _byRecording.clear();
    _complete = {
      for (final i in value)
        if (i.status == 'complete') i.track.key: i,
    };
    for (final item in _complete.values) {
      (_byRecording[_recording(item.track)] ??= []).add(item);
    }
  }

  final _byRecording = <String, List<MusicDownload>>{};
  Map<String, MusicDownload> _complete = {};
  String _recording(MusicTrack track) =>
      '${track.title.trim().toLowerCase()}|${track.artist.trim().toLowerCase()}';

  /// Cross-source matching is conservative: keep ambiguous recordings separate.
  MusicDownload? localFor(MusicTrack track) {
    final exact = completed(track);
    if (exact != null) return exact;
    if (track.artist.trim().isEmpty || !repository.allowed(track)) return null;
    final candidates =
        (_byRecording[_recording(track)] ?? const <MusicDownload>[])
            .where(
              (item) =>
                  repository.allowed(item.track) &&
                  (item.track.duration == Duration.zero ||
                      track.duration == Duration.zero ||
                      (item.track.duration - track.duration).inMilliseconds
                              .abs() <=
                          2000),
            )
            .toList();
    return candidates.length == 1 ? candidates.single : null;
  }

  MusicDownload? completed(MusicTrack track) {
    final exact = _complete[track.key];
    return exact != null && repository.allowed(exact.track) ? exact : null;
  }

  List<MusicTrack> searchLocal(String query) {
    final words = query.toLowerCase().trim().split(RegExp(r'\s+'));
    if (words.every((word) => word.isEmpty)) return [];
    return [
      for (final item in _complete.values)
        if (repository.allowed(item.track) &&
            words.every(
              ('${item.track.title} ${item.track.artist}'.toLowerCase())
                  .contains,
            ))
          item.track,
    ];
  }

  final _jobs = <String, _MusicDownloadJob>{};
  final _removing = <String>{};
  final _waiting = <_MusicDownloadJob>[];
  final _reservations = <_MusicDownloadJob>{};
  int _running = 0;
  int _budgetRevision = 0;
  int _measuredRevision = -1;
  Future<int>? _measurement;
  final _pendingCleanup = <String>{};
  Completer<void>? _idle;
  Future<void>? _loaded;
  bool _closed = false;
  String id(MusicTrack track) => stableId(track.key);
  Directory directory(MusicTrack track) =>
      Directory(p.join(root.path, id(track)));
  Future<void> load() => _loaded ??= _load();

  Future<void> _load() async {
    try {
      final pending = await db.rows(
        "SELECT key FROM app_meta WHERE key GLOB 'music_cleanup:*'",
      );
      for (final row in pending) {
        final key = (row['key'] as String).substring('music_cleanup:'.length);
        if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) continue;
        _pendingCleanup.add(key);
        try {
          await _cleanup(key);
        } on Exception {
          // A locked file can be retried on the next start or download.
        }
      }
      await _read(recover: true);
    } catch (_) {
      _loaded = null;
      rethrow;
    }
  }

  Future<void> _read({bool recover = false}) async {
    final rows = await db.rows(
      "SELECT key,value FROM app_meta WHERE key GLOB 'music_download:*'",
    );
    final result = <MusicDownload>[];
    for (final row in rows) {
      try {
        final data = jsonDecode(row['value'] as String) as Map;
        if (recover && {'queued', 'downloading'}.contains(data['status'])) {
          data['status'] = 'paused';
          await db.write('UPDATE app_meta SET value=? WHERE key=?', [
            jsonEncode(data),
            row['key'],
          ]);
        }
        final item = MusicDownload(
          MusicTrack.fromJson(data['track'] as Map),
          recover && {'queued', 'downloading'}.contains(data['status'])
              ? 'paused'
              : data['status'] as String,
          data['bytes'] as int,
          entry: data['entry'] as String?,
          error: data['error'] as String?,
        );
        if (recover &&
            item.status == 'complete' &&
            item.entry != null &&
            !await File(
              p.join(directory(item.track).path, item.entry!),
            ).exists()) {
          data['status'] = 'failed';
          data['error'] = '离线文件缺失，请重试下载。';
          await db.write('UPDATE app_meta SET value=? WHERE key=?', [
            jsonEncode(data),
            row['key'],
          ]);
          result.add(
            MusicDownload(
              item.track,
              'failed',
              item.bytes,
              error: data['error'] as String,
            ),
          );
        } else {
          result.add(item);
        }
      } catch (_) {
        /* Preserve corrupt metadata, never use it as a path. */
      }
    }
    items = result;
    if (!_closed) notifyListeners();
  }

  Future<void> _save(
    MusicTrack track,
    String status, {
    int bytes = 0,
    String? entry,
    String? error,
  }) async {
    await db.setMetadata(
      'music_download:${id(track)}',
      jsonEncode({
        'track': track.toJson(),
        'status': status,
        'bytes': bytes,
        'entry': entry,
        'error': error,
      }),
      MetadataDomain.musicDownloads,
    );
    final updated = MusicDownload(
      track,
      status,
      bytes,
      entry: entry,
      error: error,
    );
    items = [
      for (final item in items)
        if (item.track.key == track.key) updated else item,
      if (!items.any((item) => item.track.key == track.key)) updated,
    ];
    if (!_closed) notifyListeners();
  }

  void _policyChanged() {
    for (final job in _jobs.values) {
      final media = job.media;
      if (!repository.allowed(job.track) ||
          (media != null && !repository.allowed(media))) {
        job.token.cancel();
      }
    }
  }

  Future<void> download(MusicTrack track) async {
    final access = moduleAccess?.call();
    access?.check();
    await load();
    final key = id(track);
    if (_closed || _removing.contains(key)) return;
    if (_pendingCleanup.contains(key)) {
      _removing.add(key);
      try {
        await _cleanup(key);
      } finally {
        _removing.remove(key);
      }
      if (_closed) return;
    }
    if (_jobs[key] case final job?) {
      if (!job.token.isCancelled) return;
      await job.queued;
      await job.active?.future;
      if (_closed ||
          _removing.contains(key) ||
          (_jobs[key] != null && !identical(_jobs[key], job))) {
        return;
      }
    }
    access?.check();
    if (!repository.allowed(track)) throw const FormatException('歌曲已被过滤');
    if (!track.canDownload) {
      throw const FormatException('该音源未开放此歌曲下载');
    }
    if (items.any(
      (item) => item.track.key == track.key && item.status == 'complete',
    )) {
      return;
    }
    final occupied = {for (final item in items) id(item.track), ..._jobs.keys};
    if (occupied.length >= 500 && !occupied.contains(key)) {
      throw const FormatException('离线任务最多 500 项');
    }

    final job = _jobs[key] = _MusicDownloadJob(track);
    job.queued = _save(track, 'queued').catchError((
      Object error,
      StackTrace stack,
    ) {
      if (identical(_jobs[key], job)) _jobs.remove(key);
      Error.throwWithStackTrace(error, stack);
    });
    _idle ??= Completer<void>();
    _waiting.add(job);
    _pump();
    await job.queued;
  }

  void _pump() {
    final limit = repository.limit(TaskPool.musicDownloads);
    while (_running < limit && _waiting.isNotEmpty) {
      final job = _waiting.removeAt(0);
      final key = id(job.track);
      job.active = Completer<void>();
      _running++;
      unawaited(
        job.queued
            .then((_) => _execute(key, job))
            .catchError((Object _) {})
            .whenComplete(() {
              if (_reservations.remove(job)) _budgetRevision++;
              if (identical(_jobs[key], job)) _jobs.remove(key);
              job.active!.complete();
              _running--;
              _pump();
            }),
      );
    }
    if (_running == 0 && _waiting.isEmpty) {
      _idle?.complete();
      _idle = null;
    }
  }

  Future<void> suspendModule() {
    for (final job in _jobs.values) {
      job.token.cancel();
    }
    return idle;
  }

  Future<void> _execute(String key, _MusicDownloadJob job) async {
    if (_closed || !identical(_jobs[key], job)) return;
    final track = job.track;
    final token = job.token;
    if (token.isCancelled) {
      final item = items.where((i) => i.track.key == track.key).firstOrNull;
      if (item?.status == 'queued') {
        await _save(track, 'paused', bytes: item!.bytes);
      }
      return;
    }
    await _run(job);
  }

  // A transfer may grow up to maxBytes. When space is tight, wait for an
  // existing writer to settle and count its actual size before starting.
  Future<int> _reserve(_MusicDownloadJob job, Uri uri) async {
    while (true) {
      job.token.check();
      final revision = _budgetRevision;
      if (_measuredRevision != revision) {
        _measurement = null;
        _measuredRevision = revision;
      }
      final measurement = _measurement ??= _retainedBytes();
      final int retained;
      try {
        retained = await measurement;
      } catch (_) {
        if (identical(_measurement, measurement)) _measurement = null;
        rethrow;
      }
      final reusable = await _reusableBytes(job.track, uri);
      job.token.check();
      if (revision != _budgetRevision) continue;
      final available =
          totalBytes - retained + reusable - _reservations.length * maxBytes;
      if (available >= maxBytes || _reservations.isEmpty) {
        // The next reservation observes the current set synchronously. Its
        // full budget covers any growth until the writer releases its slot.
        _reservations.add(job);
        return available.clamp(0, maxBytes);
      }
      final cancelled = Completer<void>();
      final unlink = job.token.listen(cancelled.complete);
      try {
        await Future.any([
          cancelled.future,
          for (final other in _reservations) other.active!.future,
        ]);
      } finally {
        unlink();
      }
    }
  }

  Future<void> _run(_MusicDownloadJob job) async {
    final track = job.track;
    final token = job.token;
    var bytes = 0;
    try {
      token.check();
      final media = job.media =
          await (resolve?.call(track, token) ??
              repository.resolve(track, token, refresh: true));
      _requireAllowed(job, media);
      if (!media.canDownload) throw const FormatException('该音源未开放此歌曲下载');
      final dir = directory(track);
      await dir.create(recursive: true);
      final budget = await _reserve(job, media.url);
      if (budget <= 0) throw const FileSystemException('音乐离线空间已满，请删除部分下载');
      Future<void> progress(int completed, int total, int size) async {
        bytes = size;
        token.check();
        await _save(track, 'downloading', bytes: bytes);
      }

      await _save(track, 'downloading');
      final policy = HeaderPolicy({media.url: repository.headers(media)});
      String entry;
      if (media.url.path.toLowerCase().endsWith('.m3u8')) {
        entry = await HlsDownload(
          id: 'music:${id(track)}',
          directory: dir,
          fetcher: fetcher,
          http: http,
          policy: policy,
          cancellation: token,
          maxBytes: budget,
          onProgress: progress,
        ).run(media.url);
      } else {
        entry = _audioName(media.url);
        await downloadMp4(
          uri: media.url,
          directory: dir,
          http: http,
          policy: policy,
          cancellation: token,
          maxBytes: budget,
          progress: progress,
          validate: validate,
          fileName: entry,
        );
      }
      _requireAllowed(job, media);
      await _save(track, 'complete', bytes: bytes, entry: entry);
    } catch (_) {
      await _save(
        track,
        token.isCancelled ? 'paused' : 'failed',
        bytes: bytes,
        error: token.isCancelled ? null : '下载未完成，可重试；请检查音源及剩余容量。',
      );
    }
  }

  void _requireAllowed(_MusicDownloadJob job, MusicTrack media) {
    if (!repository.allowed(job.track) || !repository.allowed(media)) {
      job.token.cancel();
    }
    job.token.check();
  }

  Future<int> _reusableBytes(MusicTrack track, Uri uri) async {
    if (uri.path.toLowerCase().endsWith('.m3u8')) {
      return (await fetcher.store.pinnedResources(
        'music:${id(track)}',
      )).values.fold<int>(0, (sum, value) => sum + value);
    }
    final part = File(p.join(directory(track).path, '${_audioName(uri)}.part'));
    return await part.exists() ? await part.length() : 0;
  }

  Future<int> _retainedBytes() async {
    var bytes = 0;
    PerformanceCounters.add('music.downloads.pin_batches');
    final pins = await fetcher.store.pinnedResourcesFor({
      for (final item in items) 'music:${id(item.track)}',
      for (final key in _pendingCleanup) 'music:$key',
    });
    for (final owner in pins.values) {
      bytes += owner.values.fold(0, (sum, value) => sum + value);
    }
    if (await root.exists()) {
      PerformanceCounters.add('music.downloads.directory_scans');
      await for (final file in root.list(recursive: true, followLinks: false)) {
        if (file is File) {
          try {
            bytes += await file.length();
          } on PathNotFoundException {
            // Another writer may have finalized its .part file during listing.
            if (_reservations.isEmpty) rethrow;
          }
        }
      }
    }
    return bytes;
  }

  Future<void> pause(MusicTrack track) async {
    await load();
    final key = id(track);
    final job = _jobs[key];
    if (job == null) return;
    final token = job.token;
    token.cancel();
    await job.queued;
    if (!identical(_jobs[key], job)) return;
    if (job.active case final done?) {
      await done.future;
    } else {
      final item = items.where((i) => i.track.key == track.key).firstOrNull;
      if (item?.status == 'queued') {
        await _save(track, 'paused', bytes: item!.bytes);
      }
    }
  }

  Future<OfflineSession?> open(MusicTrack track) async {
    await load();
    if (_removing.contains(id(track))) return null;
    final item = items
        .where((i) => i.track.key == track.key && i.status == 'complete')
        .firstOrNull;
    if (item == null) return null;
    if (!repository.allowed(track)) throw const FormatException('歌曲已被过滤');
    final entry = item.entry;
    if (entry == null || entry.isEmpty) {
      throw const FormatException('下载记录不完整，请重新下载');
    }
    try {
      return await offline.open('music:${id(track)}', directory(track), entry);
    } catch (_) {
      await _save(
        track,
        'failed',
        bytes: item.bytes,
        error: '离线文件缺失或损坏，请重试下载。',
      );
      rethrow;
    }
  }

  Future<void> remove(MusicTrack track) async {
    if (!_removing.add(id(track))) return;
    try {
      await _remove(track);
    } finally {
      _removing.remove(id(track));
    }
  }

  Future<void> _remove(MusicTrack track) async {
    await pause(track);
    if (offline.isPlaying('music:${id(track)}')) {
      throw const FormatException('请先停止这首歌曲再删除下载');
    }
    final key = id(track);
    _jobs.remove(key);
    await db.atomic(() async {
      await db.write('INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)', [
        'music_cleanup:$key',
        '1',
      ]);
      await db.write('DELETE FROM app_meta WHERE key=?', [
        'music_download:$key',
      ]);
    }, tables: const {'app_meta'});
    _pendingCleanup.add(key);
    items = items.where((item) => item.track.key != track.key).toList();
    if (!_closed) notifyListeners();
    await _cleanup(key);
  }

  Future<void> _cleanup(String key) async {
    final dir = Directory(p.join(root.path, key));
    final base = p.normalize(p.absolute(root.path));
    final target = p.normalize(p.absolute(dir.path));
    if (!p.isWithin(base, target)) throw const FormatException('无效的下载目录');
    if (offline.isPlaying('music:$key')) throw const FormatException('请先停止播放');
    await fetcher.store.unpin('music:$key');
    if (await dir.exists()) await dir.delete(recursive: true);
    await db.write('DELETE FROM app_meta WHERE key=?', ['music_cleanup:$key']);
    _pendingCleanup.remove(key);
    _budgetRevision++;
  }

  Future<void> close() async {
    _closed = true;
    for (final job in _jobs.values) {
      job.token.cancel();
    }
    await idle;
    repository.policy?.removeListener(_policyChanged);
    super.dispose();
  }
}

String _audioName(Uri uri) {
  final extension = p.extension(uri.path).toLowerCase();
  return 'audio${{'.mp3', '.m4a', '.aac', '.flac', '.ogg', '.wav'}.contains(extension) ? extension : '.mp3'}';
}

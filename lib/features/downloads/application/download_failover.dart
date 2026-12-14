import '../../settings/domain/task_pool.dart';
import 'dart:async';
import 'dart:convert';
import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../../../core/network/request_scheduler.dart';
import '../../catalog/data/provider_factory.dart';
import '../../catalog/domain/catalog_item.dart';
import '../../catalog/domain/work_identity.dart';
import '../../settings/application/settings_controller.dart';
import '../../sources/data/source_repository.dart';
import '../domain/download_task.dart';
import '../domain/download_location.dart';

final class DownloadFailover {
  const DownloadFailover(this.sources, this.network, this.settings);
  final SourceRepository sources;
  final DocumentClient network;
  final SettingsController settings;

  CatalogItem _identity(Map row) => CatalogItem(
    sourceId: '',
    id: '',
    title: row['title'] as String,
    year: row['year'] as String? ?? '',
    category: row['category'] as String? ?? '',
    director: row['director'] as String? ?? '',
    remarks: row['remarks'] as String? ?? '',
  );

  CatalogItem? _taskIdentity(DownloadTask task) {
    final raw = task.row['work_json'];
    if (raw is! String) return null;
    try {
      return _identity(jsonDecode(raw) as Map);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<DownloadLocation?> find(
    DownloadTask task,
    CancellationToken parent,
    Set<String> excluded, {
    Duration timeout = const Duration(seconds: 45),
  }) async {
    final original = _taskIdentity(task);
    if (original == null) return null;
    final candidates =
        (await sources.all())
            .where(
              (s) =>
                  s.available &&
                  !excluded.contains(s.id) &&
                  (sources.policy?.sourceAllowed(s) ??
                      (!settings.value.filterAdult ||
                          s.classification != 'adult')),
            )
            .toList()
          ..sort(
            (a, b) => (a.latencyMs ?? 999999).compareTo(b.latencyMs ?? 999999),
          );
    final token = CancellationToken();
    final unlink = parent.listen(token.cancel);
    final deadline = Timer(timeout, token.cancel);
    DownloadLocation? found;
    var index = 0;
    Future<void> worker() async {
      while (index < candidates.length && !token.isCancelled && found == null) {
        final source = candidates[index++];
        final child = CancellationToken();
        final remove = token.listen(child.cancel);
        final timer = Timer(const Duration(seconds: 8), child.cancel);
        try {
          final provider = createVodProvider(
            source,
            network,
            cancellation: child,
            priority: RequestPriority.background,
            policy: sources.policy,
          );
          final results = await provider.search(original.title);
          final matches = results.items
              .where((i) => sameDownloadWork(original, i))
              .toList();
          if (matches.length != 1) continue;
          final detail = await provider.detail(matches.single.id);
          if (!sameDownloadWork(original, detail)) continue;
          for (final line in detail.lines) {
            final episodes = matchingEpisodes(
              task.row['episode_label'] as String,
              line.episodes,
            );
            if (episodes.length != 1 ||
                !line.episodes[episodes.single].playable) {
              continue;
            }
            final media = await provider.resolve(
              line.episodes[episodes.single],
            );
            if (!token.isCancelled && found == null) {
              found = DownloadLocation(
                detail,
                line,
                Episode(line.episodes[episodes.single].label, media.uri),
                media.headers,
              );
              token.cancel();
            }
            break;
          }
        } catch (_) {
          if (parent.isCancelled) return;
        } finally {
          timer.cancel();
          remove();
        }
      }
    }

    try {
      await Future.wait(
        List.generate(
          candidates.length.clamp(
            0,
            settings.value.limit(TaskPool.cinemaDownloadFallback),
          ),
          (_) => worker(),
        ),
      );
      parent.check();
      return found;
    } finally {
      deadline.cancel();
      unlink();
    }
  }
}

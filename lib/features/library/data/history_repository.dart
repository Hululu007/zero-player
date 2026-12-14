import '../../../core/persistence/app_database.dart';
import '../../../core/diagnostics/performance_counters.dart';
import '../../supervision/application/content_policy.dart';
import '../../supervision/data/content_records.dart';
import '../../../core/text/display_text.dart';
import '../../catalog/domain/catalog_item.dart';
import '../../sources/domain/video_source.dart';

final class WatchEntry {
  const WatchEntry(this.row);
  final Map<String, Object?> row;
  String get id => row['id'] as String;
  String? get episodeKey => id.contains(':') ? id.split(':').last : null;

  int? matchEpisode(PlayLine line) =>
      line.matchEpisode(row['episode_label'] as String, episodeKey);

  String get sourceId => row['source_id'] as String;
  String get remoteId => row['remote_id'] as String;
  String get title => displayText(row['title'] as String);
  String get poster => row['poster'] as String;
  String get line => displayText(row['line_name'] as String);
  String get episode => displayText(row['episode_label'] as String);
  Duration get position => Duration(milliseconds: row['position_ms'] as int);
  Duration get duration => Duration(milliseconds: row['duration_ms'] as int);
}

final class HistoryRepository {
  const HistoryRepository(this.db, {this.policy});
  final ContentPolicy? policy;
  final AppDatabase db;
  Stream<void> get changes =>
      db.changesFor(const {'watch_history', 'local_videos', 'content_records'});
  bool allows(WatchEntry entry) => recordAllowed(policy, entry.row);
  Future<List<WatchEntry>> recentWorks() async {
    PerformanceCounters.add('history.recent_works.calls');
    return _allowedWindow(
      'SELECT * FROM (SELECT h.*, m.value AS content_record, ROW_NUMBER() OVER '
      '(PARTITION BY source_id,remote_id ORDER BY updated_at DESC) AS recent '
      "FROM watch_history h LEFT JOIN app_meta m ON m.key='content_label:'||h.source_id||':'||h.remote_id) WHERE recent=1 ORDER BY updated_at DESC,id",
      50,
    );
  }

  Future<List<WatchEntry>> all() => _allowedWindow(
    "SELECT h.*,m.value AS content_record FROM watch_history h LEFT JOIN app_meta m ON m.key='content_label:'||h.source_id||':'||h.remote_id ORDER BY updated_at DESC,h.id",
    500,
  );

  Future<List<WatchEntry>> _allowedWindow(String sql, int limit) async {
    final result = <WatchEntry>[];
    var offset = 0;
    while (result.length < limit) {
      final rows = await db.rows('$sql LIMIT ? OFFSET ?', [limit, offset]);
      result.addAll(
        rows.where((row) => recordAllowed(policy, row)).map(WatchEntry.new),
      );
      if (rows.length < limit) break;
      offset += rows.length;
    }
    return result.where(allows).take(limit).toList();
  }

  Future<WatchEntry?> latest(String sourceId, String remoteId) async {
    final rows = await db.rows(
      'SELECT * FROM watch_history WHERE source_id=? AND remote_id=? ORDER BY updated_at DESC LIMIT 1',
      [sourceId, remoteId],
    );
    return rows.isEmpty ? null : WatchEntry(rows.first);
  }

  Future<WatchEntry?> episodeEntry(
    String sourceId,
    String remoteId,
    String line,
    String episode, {
    String? episodeKey,
  }) async {
    final rows = await db.rows(
      'SELECT * FROM watch_history WHERE source_id=? AND remote_id=? '
      'AND line_name=? AND episode_label=? ORDER BY updated_at DESC',
      [sourceId, remoteId, line, episode],
    );
    return rows
        .map(WatchEntry.new)
        .where((entry) => entry.episodeKey == episodeKey)
        .firstOrNull;
  }

  Future<void> save(
    CatalogItem item,
    PlayLine line,
    Episode episode,
    Duration position,
    Duration duration,
  ) async {
    if (duration < Duration.zero ||
        (duration == Duration.zero && position <= Duration.zero)) {
      return;
    }
    policy?.requireItem(item);
    await db.atomic(() async {
      await rememberContent(db, item);
      final base = stableId(
        '${item.sourceId}|${item.id}|${line.name}|${episode.label}',
      );
      final key = line.historyKey(episode);
      final id = key == null ? base : '$base:$key';
      await db.write(
        '''INSERT INTO watch_history(id,source_id,remote_id,title,year,poster,line_name,episode_label,
      position_ms,duration_ms,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
      title=excluded.title,poster=excluded.poster,position_ms=excluded.position_ms,
      duration_ms=excluded.duration_ms,updated_at=excluded.updated_at''',
        [
          id,
          item.sourceId,
          item.id,
          item.title,
          item.year,
          item.poster,
          line.name,
          episode.label,
          position.inMilliseconds,
          duration.inMilliseconds,
          DateTime.now().millisecondsSinceEpoch,
        ],
      );
    });
  }

  Future<void> remove(String id) =>
      db.write('DELETE FROM watch_history WHERE id=?', [id]);
  Future<void> clear() => db.write('DELETE FROM watch_history');
  Future<List<String>> searches() async =>
      (await db.rows(
            'SELECT query FROM search_history ORDER BY used_at DESC LIMIT 20',
          ))
          .map((row) => row['query'] as String)
          .where((q) => policy?.textAllowed(q) ?? true)
          .toList();
  Future<void> recordSearch(String query) => db.write(
    'INSERT OR REPLACE INTO search_history(query,used_at) VALUES(?,?)',
    [query, DateTime.now().millisecondsSinceEpoch],
  );
  Future<void> clearSearches() => db.write('DELETE FROM search_history');
}

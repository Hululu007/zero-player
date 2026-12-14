import '../../settings/domain/task_pool.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../../../core/persistence/app_database.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/music_repository.dart';
import 'music_multi_search.dart';
import '../data/public_music_sources.dart';
import '../domain/music_track.dart';

enum _Outcome { success, failed, blocked }

final class MusicBrowser extends ChangeNotifier {
  MusicBrowser(this.repository, {this.db, this.moduleAccess});
  final MusicRepository repository;
  final AppDatabase? db;
  final CancellationToken Function()? moduleAccess;
  Future<void>? _loaded;
  Future<void> _writes = Future.value();
  int _choiceRevision = 0;
  int _favoritesRevision = 0;
  final _favorites = <String>{'myfreemp3'};
  final _favoriteEdits = <String, bool>{};
  CancellationToken? _request;
  bool _closed = false;
  String query = '';
  String _provider = 'all';
  String get provider => _provider;
  Set<String> get favoriteProviders => Set.unmodifiable(_favorites);
  List<String> get orderedProviders => [
    ...musicSources.keys.where(_favorites.contains),
    ...musicSources.keys.where((id) => !_favorites.contains(id)),
  ];
  int page = 1;
  bool loading = false;
  String? error;
  final _outcomes = <String, _Outcome>{};
  bool stopped = false;
  int get completedSources => _outcomes.length;
  int get failedSources =>
      _outcomes.values.where((v) => v != _Outcome.success).length;
  Set<String> get retryableSources => {
    for (final entry in _outcomes.entries)
      if (entry.value == _Outcome.failed) entry.key,
  };
  String? get sourceNotice {
    if (provider != 'all' || (!loading && !stopped && _outcomes.isEmpty)) {
      return null;
    }
    final failed = retryableSources;
    final blocked = failedSources - failed.length;
    return [
      '已完成 $completedSources/${MusicMultiSearch.providers.length} 个渠道',
      if (blocked > 0) '$blocked 个已过滤',
      if (failed.isNotEmpty)
        '暂不可用 · ${failed.map((id) => musicSources[id]).join('、')}',
    ].join(' · ');
  }

  String? preferenceNotice;
  MusicSearchResult result = const MusicSearchResult([]);
  Future<void> load() => _loaded ??= _restorePreferences();
  Future<void> _restorePreferences() async {
    final revision = _choiceRevision;
    try {
      final rows = await db?.rows(
        "SELECT key,value FROM app_meta WHERE key IN ('music_provider','music_source_favorites')",
      );
      if (rows == null) return;
      for (final row in rows) {
        try {
          final value = jsonDecode(row['value'] as String);
          if (row['key'] == 'music_provider' &&
              revision == _choiceRevision &&
              value is String &&
              (value == 'all' || musicSources.containsKey(value))) {
            _provider = value;
          } else if (row['key'] == 'music_source_favorites' &&
              value is List &&
              value.every((id) => id is String)) {
            _favorites
              ..clear()
              ..addAll(value.cast<String>().where(musicSources.containsKey));
            for (final edit in _favoriteEdits.entries) {
              edit.value
                  ? _favorites.add(edit.key)
                  : _favorites.remove(edit.key);
            }
          }
        } catch (_) {
          // Restore each preference independently if another is damaged.
        }
      }
      if (!_closed) notifyListeners();
    } catch (_) {
      // A damaged local preference must not prevent searching.
    }
  }

  void setFavorite(String id, bool value) {
    if (_closed || !musicSources.containsKey(id)) return;
    unawaited(load());
    final revision = ++_favoritesRevision;
    _favoriteEdits[id] = value;
    value ? _favorites.add(id) : _favorites.remove(id);
    preferenceNotice = null;
    if (db != null) {
      _writes = _writes
          .then((_) async {
            await load();
            await db!.setMetadata(
              'music_source_favorites',
              jsonEncode(_favorites.toList()),
              MetadataDomain.musicPreferences,
            );
          })
          .catchError((Object _) {
            if (!_closed && revision == _favoritesRevision) {
              preferenceNotice = '渠道收藏未能保存，本次仍按收藏优先搜索。';
              notifyListeners();
            }
          });
    }
    notifyListeners();
  }

  void selectProvider(String value) {
    if (_closed || !(value == 'all' || musicSources.containsKey(value))) return;
    unawaited(load());
    final revision = ++_choiceRevision;
    _provider = value;
    preferenceNotice = null;
    if (db != null) {
      _writes = _writes
          .then(
            (_) => db!.setMetadata(
              'music_provider',
              jsonEncode(value),
              MetadataDomain.musicPreferences,
            ),
          )
          .catchError((Object _) {
            if (!_closed && revision == _choiceRevision) {
              preferenceNotice = '渠道选择未能保存，本次仍可使用。';
              notifyListeners();
            }
          });
    }
    if (query.isNotEmpty) {
      unawaited(search(query));
    } else {
      notifyListeners();
    }
  }

  Future<void> search(String value, {int page = 1}) => _run(value, page: page);

  void stopSearch() {
    if (_closed || !loading) return;
    suspendModule();
    stopped = true;
    notifyListeners();
  }

  Future<void> resumeSearch() async {
    if (loading || !stopped) return;
    if (provider != 'all') return search(query, page: page);
    final pending = MusicMultiSearch.providers.toSet()
      ..removeAll(_outcomes.keys);
    await _run(query, page: page, only: pending);
  }

  Future<void> retryFailed() async {
    if (loading || stopped || provider != 'all') return;
    final failed = retryableSources;
    if (failed.isNotEmpty) await _run(query, page: page, only: failed);
  }

  Future<void> _run(
    String value, {
    required int page,
    Set<String>? only,
  }) async {
    if (_closed || moduleAccess?.call().isCancelled == true) return;
    _request?.cancel();
    final token = _request = CancellationToken();
    query = value.trim();
    this.page = page;
    loading = true;
    error = null;
    stopped = false;
    if (only == null) {
      _outcomes.clear();
      result = const MusicSearchResult([]);
    } else {
      _outcomes.removeWhere((source, _) => only.contains(source));
    }
    notifyListeners();
    try {
      await load();
      if (_closed || token.isCancelled) return;
      if (provider == 'all') {
        final normalized = repository.validateSearchQuery(query);
        final tracks = {for (final track in result.tracks) track.key: track};
        var hasNext = result.hasNext;
        await MusicMultiSearch(
          repository.search,
          concurrency: repository.limit(TaskPool.musicSearch),
        ).run(
          normalized,
          page: page,
          cancellation: token,
          favorites: favoriteProviders,
          only: only,
          onResult: (source, response, failure) {
            if (_closed || token.isCancelled) return;
            _outcomes[source] = switch (failure) {
              null => _Outcome.success,
              ContentBlocked() => _Outcome.blocked,
              _ => _Outcome.failed,
            };
            if (response != null) {
              for (final track in response.tracks) {
                tracks.putIfAbsent(track.key, () => track);
              }
              hasNext = hasNext || response.hasNext;
            }
            result = MusicSearchResult(
              List.unmodifiable(tracks.values),
              hasNext: hasNext,
            );
            notifyListeners();
          },
        );
        if (!_closed &&
            !token.isCancelled &&
            failedSources == MusicMultiSearch.providers.length) {
          error = '所有音乐渠道暂不可用或已被过滤，仍可播放本地下载。';
        }
        return;
      }
      final response = await repository.search(
        query,
        page: page,
        cancellation: token,
        provider: provider,
      );
      if (_closed || token.isCancelled) return;
      result = response;
    } catch (failure) {
      if (_closed || token.isCancelled) return;
      error = switch (failure) {
        ContentBlocked() => '搜索内容或音乐渠道已被当前过滤规则屏蔽。',
        FormatException() => failure.message,
        RemoteFailure() => failure.message,
        _ => '音乐渠道连接失败，请检查网络后重试。',
      };
    } finally {
      if (!_closed && !token.isCancelled) {
        _request = null;
        loading = false;
        notifyListeners();
      }
    }
  }

  void suspendModule() {
    _request?.cancel();
    _request = null;
    loading = false;
  }

  Future<void> close() async {
    if (!_closed) dispose();
    await _loaded;
    await _writes;
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    _request?.cancel();
    super.dispose();
  }
}

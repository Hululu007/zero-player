import 'dart:async';
import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../data/catalog_parser.dart';
import '../data/awesome_zhuiju_index.dart';
import '../data/catalog_document.dart';
import '../data/catalog_url.dart';
import '../data/source_repository.dart';
import '../domain/source_catalog.dart';
import '../domain/source_identity.dart';
import '../../live/data/live_repository.dart';
import '../../live/data/live_playlist_parser.dart';

final class CatalogPreview {
  const CatalogPreview(this.url, this.text, this.catalog);
  final Uri url;
  final String text;
  final SourceCatalog catalog;
}

final class PartialCatalogImportException extends FormatException {
  const PartialCatalogImportException(super.message);
}

final class SubscriptionService {
  SubscriptionService(this.network, this.repository, {LiveRepository? live})
    : live =
          live ??
          LiveRepository(
            repository.db,
            network,
            policy: repository.policy,
            authorize: repository.authorize,
            canEnable: repository.canEnable,
          );
  final DocumentClient network;
  final SourceRepository repository;
  final LiveRepository live;
  static const parser = JsonSourceCatalogParser();
  final _cancellation = CancellationToken();
  final _pending = <Future<void>>{};

  Future<CatalogPreview> preview(Uri url, {CancellationToken? cancellation}) =>
      _track(() async {
        final token = CancellationToken();
        final stopLifetime = _cancellation.listen(token.cancel);
        final stopCaller = cancellation?.listen(token.cancel);
        try {
          final document = await network.get(
            parseCatalogUrl(url.toString()),
            headers: const {'User-Agent': 'okhttp/4.12.0'},
            cancellation: token,
          );
          final text = await decodeCatalogDocument(document);
          token.check();
          try {
            return CatalogPreview(url, text, parser.parse(text, document.uri));
          } on FormatException {
            // A child in a multi-store can also point directly at a playlist.
            var playlist = false;
            try {
              playlist = parseLivePlaylist(text, document.uri, '').isNotEmpty;
            } on FormatException {
              // Keep the original catalog diagnostic below.
            }
            if (!playlist) rethrow;
            return CatalogPreview(
              url,
              text,
              SourceCatalog(
                sources: const [],
                references: const [],
                diagnostics: const [],
                lives: [LiveCatalogEntry(document.uri.host, url)],
              ),
            );
          }
        } finally {
          stopLifetime();
          stopCaller?.call();
        }
      });

  Future<void> import(
    CatalogPreview preview,
    String name, {
    bool enableNew = false,
    CancellationToken? cancellation,
    bool Function()? refreshLive,
  }) => _track(() async {
    cancellation?.check();
    if (preview.catalog.sources.isEmpty && preview.catalog.lives.isEmpty) {
      throw const FormatException('目录没有可导入内容，已保留上次成功内容');
    }
    await repository.applySubscription(
      preview.url,
      name,
      preview.text,
      preview.catalog.sources,
      enableNew: enableNew,
      replaceSources: preview.catalog.sources.isNotEmpty,
      validate: cancellation?.check,
    );
    cancellation?.check();
    if (refreshLive?.call() == false) return;
    await _importLives(
      preview.catalog.lives,
      vodSaved: preview.catalog.sources.isNotEmpty,
      cancellation: cancellation,
    );
  });

  Future<void> importLocal(CatalogPreview preview, {bool enableNew = false}) =>
      _track(() async {
        final urls = [
          ...preview.catalog.sources.map((entry) => entry.endpoint),
          ...preview.catalog.lives.map((entry) => entry.url),
          ...preview.catalog.lives.map((entry) => entry.epg).whereType<Uri>(),
        ];
        if (urls.any((uri) => uri.host == 'local-import.invalid')) {
          throw const FormatException('文件导入需要完整的 HTTP(S) 接口和直播地址');
        }
        await repository.db.atomic(() async {
          repository.authorize?.call();
          final existing = await repository.all(includeSuppressed: true);
          final installed = {
            for (final source in existing)
              sourceIdentity(source.kind, source.endpoint),
          };
          var added = false;
          for (final source in preview.catalog.sources) {
            if (!installed.add(
              sourceIdentity(source.kind.name, source.endpoint),
            )) {
              continue;
            }
            _cancellation.check();
            await repository.saveManual(
              source.name,
              source.endpoint,
              enabled: enableNew,
              kind: source.kind.name,
              classification: source.classification,
              deduplicateSources: false,
            );
            added = true;
          }
          if (added) {
            await repository.deduplicate(
              preferred: existing.map((s) => s.id).toSet(),
            );
          }
        }, tables: SourceRepository.tables);
        await _importLives(
          await _newLiveLists(preview.catalog.lives),
          vodSaved: preview.catalog.sources.isNotEmpty,
        );
      });

  Future<List<LiveCatalogEntry>> _newLiveLists(
    List<LiveCatalogEntry> entries,
  ) async {
    if (entries.isEmpty) return entries;
    if (entries.any(
      (e) =>
          e.url.host == 'local-import.invalid' ||
          e.epg?.host == 'local-import.invalid',
    )) {
      throw const FormatException('文件导入需要完整的 HTTP(S) 直播地址');
    }
    final seen = {
      for (final row in await live.lists()) Uri.parse(row['url'] as String),
    };
    return [
      for (final entry in entries)
        if (seen.add(entry.url)) entry,
    ];
  }

  Future<int> importLiveLists(
    List<LiveCatalogEntry> entries, {
    bool skipExisting = false,
  }) => _track(() async {
    final lists = skipExisting ? await _newLiveLists(entries) : entries;
    await _importLives(lists);
    return lists.length;
  });

  Future<void> _importLives(
    List<LiveCatalogEntry> entries, {
    bool vodSaved = false,
    CancellationToken? cancellation,
  }) => withLinkedCancellation(_cancellation, cancellation, (request) async {
    final failures = <String>[];
    for (final entry in entries) {
      request.check();
      try {
        await live.import(
          entry.name,
          entry.url,
          epg: entry.epg,
          headers: entry.headers,
          cancellation: request,
          existingOnly: !(repository.canEnable?.call() ?? true),
        );
      } catch (_) {
        request.check();
        failures.add(entry.name);
      }
    }
    if (failures.isNotEmpty) {
      throw PartialCatalogImportException(
        '${vodSaved ? '已保存点播配置和成功的直播列表' : '已保存成功的直播列表'}，失败的直播列表保留旧内容：${failures.join('、')}',
      );
    }
  });

  Future<List<CatalogPreview>> selectedChildren(
    List<CatalogReference> selected, {
    CancellationToken? cancellation,
    void Function(Uri, Object)? onFailure,
    bool liveOnly = false,
  }) => _track(() async {
    final result = <CatalogPreview>[];
    final visited = <Uri>{};
    var totalBytes = 0;
    var totalEntries = 0;
    Future<void> walk(Uri uri, int depth) async {
      _cancellation.check();
      cancellation?.check();
      if (visited.contains(uri)) return;
      if (depth > 3 || visited.length >= 50) {
        throw const FormatException('多仓展开超过深度或数量限制');
      }
      visited.add(uri);
      final item = await preview(uri, cancellation: cancellation);
      totalBytes += item.text.length * 3;
      if (totalBytes > 20 * 1024 * 1024) {
        throw const FormatException('多仓累计体积超过限制');
      }
      final count = liveOnly
          ? item.catalog.lives.length
          : item.catalog.sources.length;
      if (totalEntries + count > 500) {
        throw const FormatException('源数量超过 500');
      }
      totalEntries += count;
      result.add(item);
      for (final child in item.catalog.references) {
        try {
          await walk(child.uri, depth + 1);
        } catch (error) {
          cancellation?.check();
          if (onFailure == null) rethrow;
          onFailure(child.uri, error);
        }
      }
    }

    for (final reference in selected) {
      try {
        await walk(reference.uri, 1);
      } catch (error) {
        cancellation?.check();
        if (onFailure == null) rethrow;
        onFailure(reference.uri, error);
      }
    }
    return result;
  });

  Future<void> refresh(
    Map<String, Object?> subscription, {
    CancellationToken? cancellation,
    bool Function()? refreshLive,
  }) => _track(() async {
    if ({
      awesomeZhuijuSubscription,
      awesomeZhuijuBuiltin,
    }.contains(subscription['url'])) {
      throw const FormatException('请在 awesome-zhuiju-free 手动同步入口更新');
    }
    try {
      final item = await preview(
        Uri.parse(subscription['url'] as String),
        cancellation: cancellation,
      );
      if (item.catalog.references.isNotEmpty &&
          item.catalog.sources.isEmpty &&
          item.catalog.lives.isEmpty) {
        throw const FormatException('此入口包含子仓，请重新预览并选择子仓');
      }
      await import(
        item,
        subscription['name'] as String,
        cancellation: cancellation,
        refreshLive: refreshLive,
      );
    } on PartialCatalogImportException catch (error) {
      _cancellation.check();
      cancellation?.check();
      await repository.subscriptionFailure(
        subscription['id'] as String,
        error.message,
      );
      rethrow;
    } catch (_) {
      _cancellation.check();
      cancellation?.check();
      await repository.subscriptionFailure(
        subscription['id'] as String,
        '刷新失败，已保留上次成功内容',
      );
      rethrow;
    }
  });

  Future<void> refreshDue({
    CancellationToken? cancellation,
    bool Function()? refreshLive,
  }) => _track(() async {
    for (final row in await repository.subscriptions()) {
      if (_cancellation.isCancelled || cancellation?.isCancelled == true) {
        return;
      }
      if (row['paused'] == 1 ||
          {
            awesomeZhuijuSubscription,
            awesomeZhuijuBuiltin,
          }.contains(row['url'])) {
        continue;
      }
      final last = row['last_success'] as int? ?? 0;
      final due =
          DateTime.now().millisecondsSinceEpoch - last >
          (row['refresh_hours'] as int) * 3600000;
      if (due) {
        try {
          await refresh(
            row,
            cancellation: cancellation,
            refreshLive: refreshLive,
          );
        } catch (_) {
          // The stored message distinguishes partial updates from full failure.
        }
      }
    }
  });

  Future<T> _track<T>(Future<T> Function() operation) async {
    _cancellation.check();
    final done = Completer<void>();
    _pending.add(done.future);
    try {
      return await operation();
    } finally {
      done.complete();
      _pending.remove(done.future);
    }
  }

  Future<void> close() async {
    _cancellation.cancel();
    await Future.wait(_pending.toList());
  }
}

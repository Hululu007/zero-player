import '../../settings/domain/task_pool.dart';
import 'dart:convert';

import '../../../core/network/document_client.dart';
import '../../../core/network/cancellation_token.dart';
import '../../../core/persistence/app_database.dart';
import '../../../core/diagnostics/performance_counters.dart';
import '../../sources/domain/video_source.dart';
import '../domain/live_channel.dart';
import 'epg_parser.dart';
import 'live_playlist_parser.dart';
import 'playlist_channels.dart';
import 'playlist_epg.dart';
import 'live_audit_defaults.dart';
import 'live_health_repository.dart';
import '../domain/live_health.dart';
import 'live_row_decoder.dart';
import '../domain/channel_merge.dart';
import '../domain/epg_channel_match.dart';
import '../../supervision/application/content_policy.dart';

final class LiveRepository {
  const LiveRepository(
    this.db,
    this.network, {
    this.defaults,
    this.policy,
    this.authorize,
    this.canEnable,
    this.verifyUpdates,
    this.moduleAccess,
  });
  final AppDatabase db;
  final DocumentClient network;
  final LiveAuditDefaults? defaults;
  final ContentPolicy? policy;
  final void Function()? authorize;
  final bool Function()? canEnable;
  final CancellationToken Function()? moduleAccess;
  final Future<void> Function(
    List<LiveChannel>,
    CancellationToken?, {
    bool force,
  })?
  verifyUpdates;

  Future<List<Map<String, Object?>>> lists() =>
      db.rows('''SELECT l.*, q.value AS quarantine_reason,
        CASE WHEN q.key IS NOT NULL OR m.value='false' THEN 0 ELSE 1 END AS enabled
        FROM live_lists l
        LEFT JOIN app_meta m ON m.key='live_list_enabled:'||l.id
        LEFT JOIN app_meta q ON q.key='builtin_live_quarantined:'||l.id
        ORDER BY l.name''');
  Future<void> setListEnabled(String id, bool enabled) => db.atomic(() async {
    if (enabled) {
      authorize?.call();
      await _requireListAvailable(id);
    }
    await db.setMetadata(
      'live_list_enabled:$id',
      jsonEncode(enabled),
      MetadataDomain.live,
    );
  }, tables: const {});

  Future<void> _requireListAvailable(String id) async {
    final marker = await db.rows('SELECT value FROM app_meta WHERE key=?', [
      'builtin_live_quarantined:$id',
    ]);
    if (marker.isNotEmpty) {
      throw FormatException(marker.single['value'] as String);
    }
  }

  Future<void> removeList(String id) => db.atomic(() async {
    await db.customStatement('DELETE FROM live_lists WHERE id=?', [id]);
    await db.customStatement('DELETE FROM app_meta WHERE key=?', [
      'builtin_live_curated:$id',
    ]);
  });

  Future<void> setGuide(String id, Uri? url) async {
    authorize?.call();
    if (url != null &&
        (!{'http', 'https'}.contains(url.scheme) ||
            url.host.isEmpty ||
            url.userInfo.isNotEmpty)) {
      throw const FormatException('节目表需要有效的 HTTP(S) XMLTV 地址');
    }
    await db.write('UPDATE live_lists SET epg_url=? WHERE id=?', [
      url?.toString() ?? '',
      id,
    ]);
  }

  Future<void> import(
    String name,
    Uri url, {
    Uri? epg,
    Map<String, String> headers = const {},
    CancellationToken? cancellation,
    bool existingOnly = false,
  }) => withLinkedCancellation(
    moduleAccess?.call(),
    cancellation,
    (token) => _import(name, url, epg, headers, token, existingOnly),
  );

  Future<void> _import(
    String name,
    Uri url,
    Uri? epg,
    Map<String, String> headers,
    CancellationToken cancellation,
    bool existingOnly,
  ) async {
    final id = stableId(url.toString());
    if (existingOnly &&
        (await db.rows('SELECT id FROM live_lists WHERE id=?', [id])).isEmpty) {
      return;
    }
    await _requireListAvailable(id);
    try {
      if (headers.isEmpty) {
        final saved = await db.rows('SELECT value FROM app_meta WHERE key=?', [
          'live_headers:$id',
        ]);
        if (saved.isNotEmpty) {
          headers = Map<String, String>.from(
            jsonDecode(saved.first['value'] as String),
          );
        }
      }
      final curated = await db.rows(
        'SELECT l.snapshot FROM live_lists l JOIN app_meta m ON m.key=? WHERE l.id=?',
        ['builtin_live_curated:$id', id],
      );
      if (curated.firstOrNull?['snapshot'] case final String snapshot) {
        // Retest the shipped shortlist. The upstream full list can contain
        // unreviewed or duplicate routes and is curated during maintenance.
        await importText(
          name,
          url,
          snapshot,
          epg: epg ??= await _importGuide(id, snapshot, url),
          headers: headers,
          existingOnly: existingOnly,
          cancellation: cancellation,
          forceVerify: true,
        );
      } else {
        final doc = await network.get(
          url,
          headers: headers,
          cancellation: cancellation,
          maxBytes: 8 * 1024 * 1024,
        );
        epg ??= await _importGuide(id, doc.text, doc.uri);
        await importText(
          name,
          url,
          doc.text,
          base: doc.uri,
          epg: epg,
          headers: headers,
          existingOnly: existingOnly,
          cancellation: cancellation,
        );
      }
    } catch (_) {
      if (!cancellation.isCancelled) {
        await db.write('UPDATE live_lists SET error=? WHERE id=?', [
          '更新失败，保留旧列表',
          id,
        ]);
      }
      rethrow;
    }
    if (epg != null) {
      try {
        await refreshEpg(epg, cancellation: cancellation);
      } catch (_) {
        cancellation.check();
        await db.write('UPDATE live_lists SET error=? WHERE id=?', [
          '频道已更新，EPG 更新失败',
          id,
        ]);
      }
    }
  }

  static const fileHost = 'playlist.zero-player.invalid';

  Future<void> importFile(
    String text, {
    CancellationToken? cancellation,
  }) async {
    if (utf8.encode(text).length > 8 * 1024 * 1024) {
      throw const FormatException('直播列表超过 8 MiB');
    }
    final digest = stableId(text);
    final origin = Uri.https(fileHost, '/$digest.m3u');
    final entries = parseLivePlaylist(text, origin, digest);
    if (entries.isEmpty ||
        entries.any((c) => c.urls.any((url) => url.host == fileHost))) {
      throw const FormatException('本地列表需要完整的 HTTP(S) 频道地址');
    }
    // Keep the same list ID on repeated import so favorites and manual
    // restrictions survive. Never treat the local file as a remote feed.
    await importText(
      '本地频道 · ${digest.substring(0, 6)}',
      origin,
      text,
      cancellation: cancellation,
    );
  }

  Future<void> importText(
    String name,
    Uri url,
    String text, {
    Uri? base,
    Uri? epg,
    Map<String, String> headers = const {},
    bool existingOnly = false,
    CancellationToken? cancellation,
    bool verify = true,
    bool forceVerify = false,
    int? packagedAt,
    int? curatedRevision,
    bool verifiedPlayback = false,
  }) async {
    final access = verify ? moduleAccess?.call() : null;
    await withLinkedCancellation(access, cancellation, (token) async {
      final id = stableId(url.toString());
      final channels = parseLivePlaylist(text, base ?? url, id);
      if (channels.isEmpty) throw const FormatException('频道列表为空，保留旧列表');
      epg ??= await _importGuide(id, text, base ?? url);
      final audit = await defaults?.entries;
      var imported = <LiveChannel>[];
      await db.atomic(() async {
        token.check();
        if (!existingOnly) authorize?.call();
        await _requireListAvailable(id);
        if (existingOnly &&
            (await db.rows('SELECT id FROM live_lists WHERE id=?', [
              id,
            ])).isEmpty) {
          return;
        }
        await db.customStatement(
          'INSERT OR REPLACE INTO app_meta VALUES(?,?)',
          ['live_headers:$id', jsonEncode(headers)],
        );
        await db.customStatement(
          '''INSERT INTO live_lists(id,name,url,epg_url,snapshot,updated_at)
          VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,
          epg_url=COALESCE(excluded.epg_url,live_lists.epg_url),snapshot=excluded.snapshot,updated_at=excluded.updated_at,error=NULL''',
          [
            id,
            name,
            url.toString(),
            epg?.toString(),
            text,
            packagedAt ?? DateTime.now().millisecondsSinceEpoch,
          ],
        );
        if (curatedRevision != null) {
          await db.customStatement(
            'INSERT OR REPLACE INTO app_meta VALUES(?,?)',
            ['builtin_live_curated:$id', '$curatedRevision'],
          );
        }
        final previous = await db.rows(
          'SELECT * FROM live_channels WHERE list_id=?',
          [id],
        );
        final prepared = preparePlaylistChannels(channels, previous, headers);
        imported = [
          for (final c in prepared)
            LiveChannel(
              id: c.id,
              listId: c.listId,
              name: c.name,
              urls: c.urls,
              headers: c.headers,
              headerOrigin: url,
            ),
        ];
        if (audit != null) {
          await defaults!.apply(
            db,
            imported,
            audit,
            includeUnlisted: verifyUpdates != null,
            canEnable: canEnable?.call() ?? true,
          );
        }
        await _writePlaylistChannels(id, prepared, headers);
        if (verifiedPlayback) await _recordVerifiedPlayback(imported);
        token.check();
      });
      if (verify) {
        try {
          await verifyUpdates?.call(imported, token, force: forceVerify);
        } catch (_) {
          token.check();
          await db.write('UPDATE live_lists SET error=? WHERE id=?', [
            '频道已更新，媒体复检未完成，请重试复检',
            id,
          ]);
        }
      }
    });
  }

  Future<void> _recordVerifiedPlayback(List<LiveChannel> channels) async {
    final health = LiveHealthRepository(db, canEnable: canEnable);
    for (final channel in channels) {
      await health.record(
        channel,
        LiveHealth(
          availability: LiveAvailability.responding,
          preferredUrl: channel.urls.first.toString(),
          verifiedUrls: channel.urls.map((uri) => '$uri').toList(),
          message: '连续视频解码验证通过',
        ),
      );
    }
  }

  Future<void> _writePlaylistChannels(
    String id,
    List<LiveChannel> prepared,
    Map<String, String> headers,
  ) async {
    await db.customStatement('DELETE FROM live_channels WHERE list_id=?', [id]);
    for (final c in prepared) {
      await db.customStatement('INSERT OR REPLACE INTO app_meta VALUES(?,?)', [
        'live_metadata:${c.id}',
        jsonEncode({...c.metadata.toJson(), 'signature': c.urls.join('|')}),
      ]);
      await db.customStatement(
        '''INSERT INTO live_channels(id,list_id,name,group_name,logo,tvg_id,urls,headers)
          VALUES(?,?,?,?,?,?,?,?)''',
        [
          c.id,
          id,
          c.name,
          c.group,
          c.logo,
          c.tvgId,
          jsonEncode(c.urls.map((u) => u.toString()).toList()),
          jsonEncode({...headers, ...c.headers}),
        ],
      );
    }
  }

  Future<List<LiveChannel>> channels({bool includeBlocked = false}) async {
    PerformanceCounters.add('live.channels.calls');
    final rows = await db.rows(
      '''SELECT c.*,p.favorite,p.watched_at,l.name AS list_name,l.url AS list_url,m.value AS health,d.value AS metadata FROM live_channels c
      JOIN live_lists l ON l.id=c.list_id
      LEFT JOIN channel_preferences p ON c.id=p.channel_id
      LEFT JOIN app_meta m ON m.key='live_state:'||c.id
      LEFT JOIN app_meta d ON d.key='live_metadata:'||c.id
      LEFT JOIN app_meta s ON s.key='live_list_enabled:'||l.id
      LEFT JOIN app_meta q ON q.key='builtin_live_quarantined:'||l.id
      WHERE q.key IS NULL AND (s.value IS NULL OR s.value!='false') ''',
    );
    var available = rows
        .map(decodeLiveChannel)
        .whereType<LiveChannel>()
        .toList();
    if (defaults != null) {
      final audit = await defaults!.entries;
      await db.transaction(
        () => defaults!.apply(
          db,
          available,
          audit,
          canEnable: canEnable?.call() ?? true,
        ),
      );
      final health = {
        for (final r in await db.rows(
          "SELECT key,value FROM app_meta WHERE key GLOB 'live_state:*'",
        ))
          (r['key'] as String).substring(11): r['value'],
      };
      available = [
        for (final c in available)
          c.withHealth(LiveHealth.decode(health[c.id], c.urls)),
      ];
    }
    final missing = await db.rows(
      '''SELECT p.*,m.value AS health FROM channel_preferences p
      LEFT JOIN app_meta m ON m.key='live_state:'||p.channel_id
      WHERE p.favorite=1 AND NOT EXISTS(SELECT 1 FROM live_channels c WHERE c.id=p.channel_id)''',
    );
    final result = [
      ...available,
      for (final row in missing)
        LiveChannel(
          id: row['channel_id'] as String,
          listId: '',
          name: row['name'] as String,
          urls: const [],
          favorite: true,
          group: '暂不可用',
          listName: '订阅中暂无此频道',
          health: LiveHealth.decode(row['health'], const []),
        ),
    ];
    final merged = mergeChannelAliases(result);
    policy?.rememberChannels(merged);
    return includeBlocked
        ? merged
        : merged.where((c) => policy?.channelAllowed(c) ?? true).toList();
  }

  Future<void> favorite(LiveChannel channel, bool value) => db.atomic(() async {
    for (final entry in channel.entries) {
      await db.customStatement(
        '''INSERT INTO channel_preferences(channel_id,name,favorite)
        VALUES(?,?,?) ON CONFLICT(channel_id) DO UPDATE SET favorite=excluded.favorite,name=excluded.name''',
        [entry.id, entry.name, value ? 1 : 0],
      );
    }
  }, tables: const {'channel_preferences'});
  Future<void> watched(LiveChannel channel) => db.atomic(() async {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final entry in channel.entries) {
      await db.customStatement(
        '''INSERT INTO channel_preferences(channel_id,name,watched_at)
        VALUES(?,?,?) ON CONFLICT(channel_id) DO UPDATE SET watched_at=excluded.watched_at,name=excluded.name''',
        [entry.id, entry.name, now],
      );
    }
  }, tables: const {'channel_preferences'});

  Future<void> refreshEpg(Uri url, {CancellationToken? cancellation}) =>
      withLinkedCancellation(moduleAccess?.call(), cancellation, (token) async {
        final doc = await network.get(
          url,
          maxBytes: 20 * 1024 * 1024,
          gzip: url.path.endsWith('.gz'),
          cancellation: token,
        );
        final guide = await parseEpgGuideInBackground(
          doc.text,
          DateTime.now().toUtc(),
        );
        final programs = guide.programs;
        await db.atomic(() async {
          token.check();
          await db.customStatement(
            'INSERT OR REPLACE INTO app_meta VALUES(?,?)',
            ['epg_names:${stableId(url.toString())}', jsonEncode(guide.names)],
          );
          await db.customStatement('DELETE FROM epg_programs WHERE source=?', [
            url.toString(),
          ]);
          for (var offset = 0; offset < programs.length; offset += 500) {
            token.check();
            await db.batch((batch) {
              for (final program in programs.skip(offset).take(500)) {
                batch.customStatement(
                  'INSERT OR REPLACE INTO epg_programs VALUES(?,?,?,?,?)',
                  [
                    url.toString(),
                    program.channelId,
                    program.start.millisecondsSinceEpoch,
                    program.end.millisecondsSinceEpoch,
                    program.title,
                  ],
                );
              }
            });
          }
          token.check();
        }, tables: const {'epg_programs', 'app_meta'});
      });

  Future<List<EpgProgram>> schedule(LiveChannel channel, {Uri? from}) async {
    for (final entry in channel.entries) {
      final programs = await _scheduleEntry(entry, from: from);
      policy?.rememberPrograms(channel.name, programs);
      if (programs.isNotEmpty) {
        return programs
            .where((p) => policy?.textAllowed(p.title) ?? true)
            .toList();
      }
    }
    return [];
  }

  Future<Uri?> _guide(String listId) async {
    final rows = await db.rows('SELECT epg_url FROM live_lists WHERE id=?', [
      listId,
    ]);
    final value = rows.firstOrNull?['epg_url'];
    return value is String && value.isNotEmpty ? Uri.tryParse(value) : null;
  }

  Future<Uri?> _importGuide(String id, String text, Uri base) async {
    final rows = await db.rows('SELECT epg_url FROM live_lists WHERE id=?', [
      id,
    ]);
    final saved = rows.firstOrNull?['epg_url'];
    // An empty value is an explicit removal; NULL means no publisher guide yet.
    if (saved is String) return saved.isEmpty ? null : Uri.tryParse(saved);
    return playlistEpg(text, base);
  }

  Future<List<EpgProgram>> refreshSchedule(
    LiveChannel channel, {
    CancellationToken? cancellation,
  }) =>
      withLinkedCancellation(moduleAccess?.call(), cancellation, (token) async {
        final urls = <Uri>{};
        for (final entry in channel.entries) {
          final guide = await _guide(entry.listId);
          if (guide != null) urls.add(guide);
        }
        final queue = urls.toList();
        final errors = <Object>[];
        var cursor = 0;
        List<EpgProgram>? found;
        Future<void> worker() async {
          while (cursor < queue.length && found == null) {
            token.check();
            final uri = queue[cursor++];
            try {
              await refreshEpg(uri, cancellation: token);
              final programs = await schedule(channel, from: uri);
              if (programs.isNotEmpty) found ??= programs;
            } catch (error) {
              token.check();
              errors.add(error);
            }
          }
        }

        await Future.wait(
          List.generate(
            queue.length.clamp(
              0,
              policy?.settings.value.limit(TaskPool.liveGuide) ?? 2,
            ),
            (_) => worker(),
          ),
        );
        token.check();
        if (found != null) return found!;
        if (errors.isNotEmpty) throw errors.first;
        throw const FormatException('没有获取到节目单，请检查指南地址');
      });

  Future<List<EpgProgram>> _scheduleEntry(
    LiveChannel channel, {
    Uri? from,
  }) async {
    final list = await db.rows('SELECT epg_url FROM live_lists WHERE id=?', [
      channel.listId,
    ]);
    if (list.isEmpty || list.first['epg_url'] == null) return [];
    if (from != null && list.first['epg_url'] != from.toString()) return [];
    var id = channel.tvgId;
    if (id.isNotEmpty) {
      final ids = await db.rows(
        'SELECT DISTINCT channel_id FROM epg_programs WHERE source=?',
        [list.first['epg_url']],
      );
      id =
          matchEpgChannel(
            id,
            channel.name,
            ids.map((r) => r['channel_id']).whereType<String>(),
          ) ??
          '';
      if (id.isEmpty) return [];
    } else {
      final ids = await db.rows(
        'SELECT DISTINCT channel_id FROM epg_programs WHERE source=?',
        [list.first['epg_url']],
      );
      id =
          matchEpgChannel(
            '',
            channel.name,
            ids.map((r) => r['channel_id']).whereType<String>(),
          ) ??
          '';
      if (id.isEmpty) {
        final aliases = await db.rows(
          'SELECT value FROM app_meta WHERE key=?',
          ['epg_names:${stableId(list.first['epg_url'] as String)}'],
        );
        if (aliases.isNotEmpty) {
          final names = _epgNames(aliases.first['value']);
          final matches = names.entries
              .where(
                (entry) => entry.value.any(
                  (name) => matchEpgChannel('', channel.name, [name]) != null,
                ),
              )
              .map((entry) => entry.key)
              .toSet();
          if (matches.length == 1) id = matches.single;
        }
      }
      if (id.isEmpty) return [];
    }
    final rows = await db.rows(
      '''SELECT * FROM epg_programs WHERE source=? AND channel_id=? AND end_ms>?
      ORDER BY start_ms LIMIT 48''',
      [list.first['epg_url'], id, DateTime.now().millisecondsSinceEpoch],
    );
    return rows
        .map(
          (row) => decodeEpgProgram(
            row,
            matchedByName: channel.tvgId.isEmpty,
            sourceUrl: list.first['epg_url'] as String,
          ),
        )
        .whereType<EpgProgram>()
        .toList();
  }

  Map<String, List<String>> _epgNames(Object? raw) {
    if (raw is! String) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is List)
            entry.key as String: (entry.value as List)
                .whereType<String>()
                .toList(),
      };
    } on FormatException {
      // The next guide refresh replaces aliases; keep other guides readable.
      return const {};
    }
  }
}

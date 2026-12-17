import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../../core/channel_profile.dart';
import '../../../core/persistence/app_database.dart';
import '../domain/book.dart';
import '../domain/bundled_book_policy.dart';
import '../domain/pdf_reading_anchor.dart';
import '../domain/book_download_plan.dart';
import '../domain/book_work_archive.dart';
import '../domain/reading_mark.dart';
import 'book_source_links.dart';
import 'book_mixed_content.dart';
import 'book_download_evidence.dart';
import 'book_site_revision.dart';
import 'book_image_payload.dart';
import 'book_resource_limits.dart';
import 'book_catalog_window.dart';
import 'book_vault.dart';
import 'book_shelf_lists.dart';

part 'book_store_shelf_actions.dart';
part 'book_store_images.dart';
part 'book_store_offline.dart';
part 'book_store_reading_cache.dart';
part 'book_store_rebuilt_catalog.dart';
part 'book_store_edition_reading.dart';
part 'book_store_archive_reading.dart';
part 'book_store_text_batch.dart';
part 'book_store_work_history.dart';
part 'book_store_proof_records.dart';

final class ProvenBookText {
  const ProvenBookText(this.body, this.evidence, this.segments);
  final String body;
  final BookDownloadEvidence evidence;
  final List<BookChapterSegment> segments;
}

final class ProvenBookAudio {
  const ProvenBookAudio(this.directory, this.evidence);
  final String directory;
  final BookDownloadEvidence evidence;
}

final class BookSourceSubscription {
  const BookSourceSubscription(this.url, this.count, this.refreshedAt);
  final Uri url;
  final int count, refreshedAt;
  String get id => bookSubscriptionId(url);

  Map<String, Object> toJson() => {
    'url': url.toString(),
    'count': count,
    'refreshedAt': refreshedAt,
  };

  factory BookSourceSubscription.fromJson(Map data) => BookSourceSubscription(
    bookSourceLink(data['url'] as String),
    data['count'] as int,
    data['refreshedAt'] as int,
  );
}

/// Held only while the management page is open. A match requires the entire
/// persisted row, including user flags and rules. Never cache policy decisions.
final class BookSourceRowCache {
  Map<String, (String, BookSourceEntry)> _rows = {};
}

final class BookSourceEntry {
  const BookSourceEntry(
    this.source,
    this.enabled,
    this.favorite,
    this.group,
    this.health,
    this.checkedAt, {
    this.subscriptionId,
    this.fromCatalog = false,
    this.rulesReviewed = false,
    this.siteCookies = false,
    this.retired = false,
  });
  final BookSource source;
  final bool enabled, favorite;
  final String group, health;
  final int? checkedAt;
  final String? subscriptionId;
  final bool fromCatalog;
  // Local consent is deliberately absent from BookSource.toJson/imports.
  final bool rulesReviewed;
  final bool siteCookies;
  bool get searchReviewed => rulesReviewed && source.needsSearchReview;
  // Historical rules are needed to assess imports, never for new connections.
  final bool retired;

  BookSourceEntry withFavorite(bool value) => BookSourceEntry(
    source,
    enabled,
    value,
    group,
    health,
    checkedAt,
    subscriptionId: subscriptionId,
    fromCatalog: fromCatalog,
    rulesReviewed: rulesReviewed,
    siteCookies: siteCookies,
    retired: retired,
  );
}

/// Metadata from health checks does not change a source's discovery rules.
bool sameBookDiscoverySources(
  List<BookSourceEntry> current,
  List<BookSourceEntry> previous, {
  bool includeFavorites = false,
}) =>
    current.length == previous.length &&
    current.indexed.every((row) {
      final (index, entry) = row;
      final old = previous[index];
      return entry.source.id == old.source.id &&
          entry.enabled == old.enabled &&
          (!includeFavorites || entry.favorite == old.favorite) &&
          (identical(entry.source, old.source) ||
              _discoverySourceJson(entry.source) ==
                  _discoverySourceJson(old.source));
    });

String _discoverySourceJson(BookSource source) =>
    jsonEncode(source.toJson()..remove('updatedAt'));

final class BookShelfEntry {
  const BookShelfEntry(
    this.book,
    this.chapters,
    this.last,
    this.position,
    this.favorite,
    this.updated, {
    this.textOffset,
    this.following = false,
    this.newChapters = 0,
    this.catalogOmitted = 0,
    this.catalogRevision = '',
    this.chapterUpdatedAt,
  });
  final Book book;
  final List<BookChapter> chapters;
  final String? last;
  final double position;
  final int? textOffset;
  final bool following;
  final int newChapters;
  final int catalogOmitted;
  final String catalogRevision;
  final DateTime? chapterUpdatedAt;
  final bool favorite;
  final int updated;
}

final class BookStore {
  BookStore(this.db, {this.applyChannelProfile = false});
  final bool applyChannelProfile;
  final AppDatabase db;
  late final BookVault vault = BookVault(db, onUnlock: _repairVaultPlaintext);
  final _positionWrites = <Future<void>>{};
  bool _positionWritesClosed = false;
  BookSiteRevisions get siteRevisions => BookSiteRevisions(db);

  Future<bool> isPrivateBook(String id) async {
    await vault.ensureLoaded();
    return vault.isPrivate(id);
  }

  Future<Object?> readBookValue(Book book, String key) async {
    if (await isPrivateBook(book.id)) {
      if (!vault.unlocked) return null;
      return vault.read(key);
    }
    return read(key);
  }

  Future<void> writeBookValue(Book book, String key, Object? value) async {
    await vault.ensureLoaded();
    await db.atomic(
      () async {
        if (vault.isPrivate(book.id)) {
          if (value == null) {
            await vault.delete(key);
          } else {
            await vault.write(key, value);
          }
        } else {
          await write(key, value);
        }
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }

  Future<Object?> read(String key) async {
    final row = (await db.rows('SELECT value FROM app_meta WHERE key=?', [
      key,
    ])).firstOrNull;
    return row == null ? null : jsonDecode(row['value'] as String);
  }

  Future<void> write(String key, Object? value) => key.startsWith('books_')
      ? db.setMetadata(key, jsonEncode(value), MetadataDomain.books)
      : db.write('INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)', [
          key,
          jsonEncode(value),
        ]);

  static String _contentEpochKey(String id) => 'books_content_epoch:$id';
  static String _contentFingerprintKey(String id) =>
      'books_content_fingerprint:$id';
  static const _bumpEpochSql =
      'UPDATE app_meta SET value=CAST(CAST(value AS INTEGER)+1 AS TEXT) '
      "WHERE key=? AND value GLOB '[1-9]*' "
      "AND value NOT GLOB '*[^0-9]*' AND length(value)<18";

  Future<Map<String, int>> contentEpochs() async {
    final rows = await db.rows(
      "SELECT key,value FROM app_meta WHERE key GLOB 'books_content_epoch:*'",
    );
    final result = <String, int>{};
    for (final row in rows) {
      final id = (row['key'] as String).substring(
        'books_content_epoch:'.length,
      );
      try {
        final value = jsonDecode(row['value'] as String);
        result[id] = value is int && value >= 1 && value < 100000000000000000
            ? value
            : 0;
      } on Object {
        result[id] = 0;
      }
    }
    return result;
  }

  /// Called inside the transaction that captures the source identity.
  Future<int> ensureContentEpoch(String id, String fingerprint) async {
    final rows = await db.rows('SELECT value FROM app_meta WHERE key=?', [
      _contentEpochKey(id),
    ]);
    if (rows.isEmpty) {
      await write(_contentEpochKey(id), 1);
      await write(_contentFingerprintKey(id), fingerprint);
      return 1;
    }
    final value = jsonDecode(rows.single['value'] as String);
    if (value is! int || value < 1 || value >= 100000000000000000) {
      throw const FormatException('离线内容来源版本损坏');
    }
    final observed = await read(_contentFingerprintKey(id));
    if (observed != fingerprint) {
      if (value >= 99999999999999999) {
        throw const FormatException('离线内容来源版本超出限制');
      }
      await write(_contentEpochKey(id), value + 1);
      await write(_contentFingerprintKey(id), fingerprint);
      return value + 1;
    }
    return value;
  }

  /// Track changes to built-in rules too, including A → B → A across launches.
  Future<void> observeTrackedSources(List<BookSourceEntry> entries) async {
    final tracked = await db.rows(
      "SELECT key FROM app_meta WHERE key GLOB 'books_content_epoch:*'",
    );
    if (tracked.isEmpty) return;
    final byId = {for (final entry in entries) entry.source.id: entry.source};
    await db.atomic(() async {
      for (final row in tracked) {
        final id = (row['key'] as String).substring(
          'books_content_epoch:'.length,
        );
        final source = byId[id];
        final fingerprint = source == null
            ? 'missing'
            : bookDownloadSourceFingerprint(source);
        Object? observed;
        try {
          observed = await read(_contentFingerprintKey(id));
        } on FormatException {
          // Do not bless an old proof when its revision metadata is damaged.
        }
        if (observed == fingerprint) continue;
        await db.write(_bumpEpochSql, [_contentEpochKey(id)]);
        await write(_contentFingerprintKey(id), fingerprint);
      }
    }, tables: {'app_meta'});
  }

  Future<int> contentEpoch(String id) async {
    final rows = await db.rows('SELECT value FROM app_meta WHERE key=?', [
      _contentEpochKey(id),
    ]);
    if (rows.isEmpty) return 0;
    try {
      final value = jsonDecode(rows.single['value'] as String);
      return value is int && value >= 1 && value < 100000000000000000
          ? value
          : 0;
    } on Object {
      return 0;
    }
  }

  Future<List<BookSourceEntry>> sources(
    List<BookSource> builtins, {
    bool enabledOnly = false,
    BookSourceRowCache? rowCache,
    bool includeRetired = false,
  }) async {
    final rows = await db.rows(
      "SELECT * FROM app_meta WHERE key GLOB 'books_source:*'",
    );
    final sources = {for (final source in builtins) source.id: source};
    final states = <String, Map>{};
    final next = <String, (String, BookSourceEntry)>{};
    for (final row in rows) {
      try {
        final id = (row['key'] as String).substring('books_source:'.length);
        final raw = row['value'] as String;
        final cacheable =
            rowCache != null &&
            !includeRetired &&
            !enabledOnly &&
            !sources.containsKey(id);
        if (cacheable) {
          final previous = rowCache._rows[id];
          if (previous != null && previous.$1 == raw) {
            next[id] = previous;
            sources[id] = previous.$2.source;
            continue;
          }
        }
        final state = jsonDecode(raw) as Map;
        final custom = state['source'];
        if (applyChannelProfile &&
            !includeRetired &&
            !fullChannels &&
            state['catalog'] == true &&
            state['subscription'] == null &&
            custom is Map &&
            custom['kind'] != 'audio' &&
            !sources.containsKey(id)) {
          continue;
        }
        if (!sources.containsKey(id) &&
            custom is Map &&
            (!enabledOnly || state['enabled'] == true)) {
          final source = BookSource.fromJson(custom);
          if (source.id == id) {
            if (!includeRetired && _retired(state, source)) continue;
            if (cacheable && state['removed'] != true) {
              next[id] = (raw, _sourceEntry(source, state));
            }
            sources[id] = source;
          }
        }
        states[id] = state;
      } catch (_) {
        // Keep damaged records available for recovery.
      }
    }
    if (!enabledOnly) rowCache?._rows = next;
    return [
      for (final source in sources.values)
        if (states[source.id]?['removed'] != true &&
            (!enabledOnly ||
                (states[source.id]?['enabled'] ??
                        (source.builtin && source.defaultEnabled)) ==
                    true))
          next[source.id]?.$2 ??
              _sourceEntry(source, states[source.id] ?? const {}),
    ];
  }

  // Retain legacy rules as evidence for existing works. They cannot be
  // selected or used for network requests until explicitly imported.
  bool _retired(Map state, BookSource source) =>
      applyChannelProfile &&
      state['catalog'] == true &&
      state['subscription'] == null &&
      !source.builtin &&
      !bundledCatalogAllowed(source);

  Future<BookSourceEntry?> source(
    BookSource? builtin,
    String id, {
    bool includeRetired = false,
  }) async {
    try {
      final state = await read('books_source:$id');
      final data = state is Map ? state : const {};
      if (data['removed'] == true) return null;
      final custom = data['source'];
      final source =
          builtin ?? (custom is Map ? BookSource.fromJson(custom) : null);
      if (source == null ||
          source.id != id ||
          (!includeRetired && _retired(data, source))) {
        return null;
      }
      return _sourceEntry(source, data);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  BookSourceEntry _sourceEntry(BookSource source, Map state) => BookSourceEntry(
    source,
    state['enabled'] is bool
        ? state['enabled'] as bool
        : source.builtin && source.defaultEnabled,
    state['favorite'] == true,
    state['group'] is String ? state['group'] as String : source.group,
    state['health'] is String ? state['health'] as String : '',
    state['checkedAt'] is int ? state['checkedAt'] as int : null,
    subscriptionId: state['subscription'] is String
        ? state['subscription'] as String
        : null,
    fromCatalog: !source.builtin && state['catalog'] == true,
    rulesReviewed:
        state['enabled'] == true &&
        source.needsScriptReview &&
        state['reviewedScriptSearch'] == bookScriptApprovalKey(source),
    siteCookies:
        source.supportsLegadoCookies &&
        state['enabled'] == true &&
        state['approvedSiteCookies'] != null &&
        state['approvedSiteCookies'] == bookDownloadSourceFingerprint(source),
    retired: _retired(state, source),
  );

  Future<void> saveSource(
    BookSource source,
    Map<String, Object?> changes,
  ) async {
    final key = 'books_source:${source.id}';
    await db.atomic(() async {
      final old = await read(key);
      if ((!source.builtin && old is! Map) ||
          (old is Map && old['removed'] == true)) {
        throw const FormatException('该来源已移除');
      }
      if (changes.containsKey('source')) {
        await db.write(_bumpEpochSql, [_contentEpochKey(source.id)]);
      }
      final state = old is Map ? old : const {};
      final oldEnabled = state['enabled'] is bool
          ? state['enabled']
          : source.builtin && source.defaultEnabled;
      final changed =
          (changes.containsKey('source') &&
              jsonEncode(changes['source']) !=
                  jsonEncode(state['source'] ?? source.toJson())) ||
          (changes.containsKey('enabled') &&
              changes['enabled'] != oldEnabled) ||
          (changes.containsKey('removed') &&
              changes['removed'] != (state['removed'] == true)) ||
          (changes.containsKey('group') &&
              changes['group'] != (state['group'] ?? source.group));
      if (changed) await siteRevisions.change(source.id);
      final updated = <String, Object?>{
        if (old is Map) ...Map<String, Object?>.from(old),
        ...changes,
      };
      if (changes.containsKey('source') ||
          changes.containsKey('enabled') ||
          changes.containsKey('reviewedScriptSearch') ||
          changes['removed'] == true) {
        updated.remove('reviewedScriptSearch');
        updated.remove('approvedSiteCookies');
      }
      if (changes.containsKey('approvedSiteCookies')) {
        updated.remove('approvedSiteCookies');
      }
      await write(key, updated);
    }, tables: {'app_meta'});
  }

  Future<void> setSiteCookies(
    BookSourceEntry reviewed,
    bool enabled,
    void Function(BookSourceEntry) check,
  ) => db.atomic(() async {
    final origin = reviewed.source;
    final key = 'books_source:${origin.id}';
    final saved = await read(key);
    if (saved is! Map || saved['removed'] == true || saved['enabled'] != true) {
      throw const FormatException('请先启用该书源');
    }
    final current = _sourceEntry(
      origin.builtin ? origin : BookSource.fromJson(saved['source'] as Map),
      saved,
    );
    final fingerprint = bookDownloadSourceFingerprint(origin);
    if (current.retired ||
        !current.source.supportsLegadoCookies ||
        current.siteCookies != reviewed.siteCookies ||
        bookDownloadSourceFingerprint(current.source) != fingerprint ||
        current.source.needsScriptReview && !current.rulesReviewed && enabled) {
      throw const FormatException('书源或授权已变化，请刷新后重新确认');
    }
    check(current);
    final updated = Map.of(saved)..remove('approvedSiteCookies');
    if (enabled) updated['approvedSiteCookies'] = fingerprint;
    await siteRevisions.change(origin.id);
    await write(key, updated);
    check(current);
  }, tables: {'app_meta'});

  Future<void> deleteSource(BookSource source) => db.atomic(() async {
    await db.write(_bumpEpochSql, [_contentEpochKey(source.id)]);
    await siteRevisions.change(source.id);
    if (source.builtin) {
      await write('books_source:${source.id}', {'removed': true});
    } else {
      await db.write('DELETE FROM app_meta WHERE key=?', [
        'books_source:${source.id}',
      ]);
    }
  }, tables: {'app_meta'});

  Future<Map<String, String>> blockedSources() async {
    final value = await read('books_source_blacklist');
    return value is Map ? Map<String, String>.from(value) : {};
  }

  Future<Set<String>> blockedAliases() async {
    final value = await read('books_source_blacklist_aliases');
    return value is Map ? value.keys.whereType<String>().toSet() : {};
  }

  Future<void> setSourcesEnabled(
    Set<String> ids,
    bool enabled, {
    Map<String, String> searchReviews = const {},
  }) => db.atomic(() async {
    final rows = await db.rows(
      "SELECT key,value FROM app_meta WHERE key GLOB 'books_source:*'",
    );
    final states = {for (final row in rows) row['key']: row['value'] as String};
    await db.batch((batch) {
      for (final id in ids) {
        final key = 'books_source:$id';
        final old = states[key];
        final state = old == null
            ? <String, Object?>{}
            : jsonDecode(old) as Map;
        if (!enabled || state['enabled'] != true) {
          state.remove('approvedSiteCookies');
        }
        if (state['enabled'] != enabled) {
          batch.customStatement(BookSiteRevisions.upsertSql, [
            BookSiteRevisions.key(id),
            jsonEncode(BookSiteRevisions.newToken()),
          ]);
        }
        batch.customStatement(
          'INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)',
          [
            key,
            jsonEncode({
              ...(Map.of(state)..remove('reviewedScriptSearch')),
              'enabled': enabled,
              if (enabled) 'reviewedScriptSearch': ?searchReviews[id],
            }),
          ],
        );
      }
    });
  }, tables: {'app_meta'});

  /// Restoring a removed built-in is a source configuration change, even
  /// though the rule itself is supplied by the application bundle.
  Future<void> restoreBuiltinSource(BookSource source) => db.atomic(() async {
    final key = 'books_source:${source.id}';
    final old = await read(key);
    final state = old is Map ? old : const {};
    final oldEnabled = state['enabled'] is bool
        ? state['enabled']
        : source.defaultEnabled;
    if (state['removed'] == true || oldEnabled != true) {
      await siteRevisions.change(source.id);
    }
    await write(key, {...state, 'enabled': true, 'removed': false});
  }, tables: {'app_meta'});

  bool _requiresReview(BookSource next, BookSourceEntry? old) {
    if (old == null || !old.enabled || next.kind != BookKind.text) return false;
    final rule = next.legado;
    final previous = old.source.legado;
    if (next.endpoint != old.source.endpoint) return true;
    if (next.needsScriptReview &&
        bookDownloadSourceFingerprint(next) !=
            bookDownloadSourceFingerprint(old.source)) {
      return true;
    }
    if (rule == null || rule.cautions.isEmpty) return false;
    return previous == null ||
        jsonEncode(previous.toJson()) != jsonEncode(rule.toJson());
  }

  Future<void> writeImported(
    List<({BookSource source, BookSourceEntry? previous})> entries, {
    String? subscriptionId,
    bool fromCatalog = false,
  }) async {
    await db.atomic(() async {
      await db.batch((batch) {
        for (final (:source, :previous) in entries) {
          batch.customStatement(_bumpEpochSql, [_contentEpochKey(source.id)]);
          batch.customStatement(BookSiteRevisions.upsertSql, [
            BookSiteRevisions.key(source.id),
            jsonEncode(BookSiteRevisions.newToken()),
          ]);
          batch.customStatement(
            'INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)',
            [
              'books_source:${source.id}',
              jsonEncode({
                'source': source.toJson(),
                'enabled':
                    previous?.retired == true ||
                        _requiresReview(source, previous)
                    ? false
                    : previous?.enabled ?? false,
                if (previous?.rulesReviewed == true &&
                    source.needsScriptReview &&
                    bookDownloadSourceFingerprint(previous!.source) ==
                        bookDownloadSourceFingerprint(source))
                  'reviewedScriptSearch': bookScriptApprovalKey(source),
                if (previous?.siteCookies == true &&
                    bookDownloadSourceFingerprint(previous!.source) ==
                        bookDownloadSourceFingerprint(source))
                  'approvedSiteCookies': bookDownloadSourceFingerprint(source),
                'favorite': previous?.favorite ?? false,
                if (previous != null) 'group': previous.group,
                'subscription': ?subscriptionId,
                if (fromCatalog) 'catalog': true,
              }),
            ],
          );
        }
      });
    }, tables: {'app_meta'});
  }

  Future<List<BookSourceSubscription>> subscriptions() async {
    final rows = await db.rows(
      "SELECT value FROM app_meta WHERE key GLOB 'books_subscription:*'",
    );
    final result = <BookSourceSubscription>[];
    for (final row in rows) {
      try {
        result.add(
          BookSourceSubscription.fromJson(
            jsonDecode(row['value'] as String) as Map,
          ),
        );
      } on Object {
        // A damaged bookmark does not hide other subscriptions.
      }
    }
    return result..sort((a, b) => b.refreshedAt.compareTo(a.refreshedAt));
  }

  Future<void> saveSubscription(BookSourceSubscription subscription) =>
      write('books_subscription:${subscription.id}', subscription.toJson());

  Future<void> deleteSubscription(BookSourceSubscription subscription) =>
      db.write('DELETE FROM app_meta WHERE key=?', [
        'books_subscription:${subscription.id}',
      ]);

  Future<List<BookShelfEntry>> shelf() async {
    await vault.ensureLoaded();
    final rows = await db.rows(
      "SELECT value FROM app_meta WHERE key GLOB 'books_shelf:*'",
    );
    final result = <BookShelfEntry>[];
    for (final row in rows) {
      try {
        final entry = _entry(jsonDecode(row['value'] as String) as Map);
        if (vault.isPrivate(entry.book.id)) continue;
        result.add(entry);
      } catch (_) {
        // A bad record must not hide the rest of the shelf.
      }
    }
    return result..sort((a, b) => b.updated.compareTo(a.updated));
  }

  /// Encrypted shelf records. Empty while the vault is locked.
  Future<List<BookShelfEntry>> vaultShelf() async {
    await vault.ensureLoaded();
    if (!vault.unlocked) return [];
    final result = <BookShelfEntry>[];
    for (final id in vault.ids) {
      final raw = await vault.read('books_shelf:$id');
      if (raw is! Map) continue;
      try {
        result.add(_entry(raw));
      } catch (_) {
        // One damaged private record does not hide the others.
      }
    }
    return result..sort((a, b) => b.updated.compareTo(a.updated));
  }

  Future<BookShelfEntry?> entry(Book book) async {
    if (await isPrivateBook(book.id)) {
      if (!vault.unlocked) return null;
      final raw = await vault.read('books_shelf:${book.id}');
      return raw is Map ? _entry(raw) : null;
    }
    final raw = await read('books_shelf:${book.id}');
    return raw is Map ? _entry(raw) : null;
  }

  Future<BookShelfEntry?> detachedEntry(Book book) async {
    final raw = await readBookValue(book, 'books_detached:${book.id}');
    return raw is Map ? _entry(raw) : null;
  }

  /// Download plans outside the private space.
  Future<Map<String, BookDownloadPlan>> downloadPlans() async {
    await vault.ensureLoaded();
    final rows = await db.rows(
      "SELECT key,value FROM app_meta WHERE key GLOB 'books_download:*'",
    );
    final plans = <String, BookDownloadPlan>{};
    for (final row in rows) {
      try {
        final id = (row['key'] as String).substring('books_download:'.length);
        if (vault.isPrivate(id)) continue;
        final plan = BookDownloadPlan.fromJson(
          jsonDecode(row['value'] as String),
        );
        if (plan != null) plans[id] = plan;
      } on Object {
        // A damaged plan does not hide other downloads.
      }
    }
    return plans;
  }

  Future<Map<String, BookDownloadPlan>> vaultDownloadPlans() async {
    await vault.ensureLoaded();
    if (!vault.unlocked) return {};
    final plans = <String, BookDownloadPlan>{};
    for (final id in vault.ids) {
      final raw = await vault.read('books_download:$id');
      if (raw == null) continue;
      final plan = BookDownloadPlan.fromJson(raw);
      if (plan != null) plans[id] = plan;
    }
    return plans;
  }

  BookShelfEntry _entry(Map raw) => BookShelfEntry(
    Book.fromJson(raw['book'] as Map),
    (raw['chapters'] as List? ?? [])
        .whereType<Map>()
        .map(BookChapter.fromJson)
        .toList(),
    raw['last'] as String?,
    (raw['position'] as num?)?.toDouble() ?? 0,
    raw['favorite'] == true,
    raw['updated'] as int? ?? 0,
    textOffset: raw['textOffset'] is int ? raw['textOffset'] as int : null,
    following: raw['following'] == true,
    newChapters: raw['newChapters'] as int? ?? 0,
    catalogRevision: raw['catalogRevision'] is String
        ? raw['catalogRevision'] as String
        : '',
    catalogOmitted: raw['catalogOmitted'] is int
        ? (raw['catalogOmitted'] as int).clamp(0, 1 << 30)
        : 0,
    chapterUpdatedAt: switch (raw['chapterUpdatedAt']) {
      final int timestamp => DateTime.fromMillisecondsSinceEpoch(timestamp),
      _ => null,
    },
  );

  Future<void> _requirePrivateCapacity() async {
    final used =
        (await db.rows(
              "SELECT COALESCE(SUM(length(CAST(value AS BLOB))),0) AS bytes "
              "FROM app_meta WHERE key GLOB 'books_vault_data:*'",
            )).single['bytes']
            as int;
    if (used > BookResourceLimits.privateVaultBytes) {
      throw const BookStorageFull(private: true);
    }
  }

  Future<void> saveBook(
    Book book, {
    List<BookChapter>? chapters,
    BookChapter? last,
    double? position,
    bool clearPosition = false,
    int? textOffset,
    bool? favorite,
    bool? following,
    bool clearUpdates = false,
    bool preserveCatalog = false,
    bool completeCatalog = false,
  }) async {
    final key = 'books_shelf:${book.id}';
    await vault.ensureLoaded();
    await db.atomic(
      () async {
        final private = vault.isPrivate(book.id);
        if (private && !vault.unlocked) throw const VaultLockedException();
        final old =
            (private ? await vault.readStrict(key) : await read(key)) ??
            await readBookValue(book, 'books_detached:${book.id}');
        final window = chapters == null
            ? null
            : await _chapterWindow(
                book,
                chapters,
                old,
                preserve:
                    preserveCatalog ||
                    (following ?? (old is Map && old['following'] == true)),
                last: last,
                complete: completeCatalog,
              );
        final next = <String, Object?>{
          if (old is Map) ...old,
          'book': book.toJson(),
          if (window != null)
            'chapters': window.chapters.map((c) => c.toJson()).toList(),
          if (window != null)
            'catalogOmitted':
                !completeCatalog &&
                    preserveCatalog &&
                    window.omitted == 0 &&
                    old is Map
                ? old['catalogOmitted'] ?? 0
                : window.omitted,
          if (last != null) 'last': last.id,
          'position': ?position,
          if (position != null ||
              (last != null && (old is! Map || old['last'] != last.id)))
            'textOffset': textOffset,
          'favorite': ?favorite,
          'following': ?following,
          if (clearUpdates || following == false) 'newChapters': 0,
          'updated': DateTime.now().millisecondsSinceEpoch,
        };
        if (clearPosition) {
          next.remove('position');
          next.remove('textOffset');
        }
        if (private) {
          await vault.write(key, next);
        } else {
          await write(key, next);
        }
        if (private) {
          await vault.delete('books_detached:${book.id}');
        } else {
          await db.write('DELETE FROM app_meta WHERE key=?', [
            'books_detached:${book.id}',
          ]);
        }
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }

  /// Progress updates avoid decoding/re-encoding a potentially large catalog in
  /// Dart. SQLite preserves all other shelf fields, including follow state.
  Future<void> saveReadingPosition(
    Book book,
    BookChapter chapter,
    double fraction,
    int? textOffset, {
    String? editionScope,
    bool Function()? allowed,
  }) async {
    if (_positionWritesClosed) return;
    final write = editionScope == null
        ? _persistReadingPosition(book, chapter, fraction, textOffset)
        : _saveEditionPosition(
            book,
            chapter,
            fraction,
            textOffset,
            editionScope,
            allowed,
          );
    _positionWrites.add(write);
    try {
      await write;
    } finally {
      _positionWrites.remove(write);
    }
  }

  Future<void> finishReadingPositionWrites() async {
    _positionWritesClosed = true;
    await Future.wait([
      for (final write in _positionWrites)
        write.then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    ]);
  }

  Future<void> _persistReadingPosition(
    Book book,
    BookChapter chapter,
    double fraction,
    int? textOffset,
  ) async {
    await vault.ensureLoaded();
    await db.atomic(
      () async {
        await _saveReadingPosition(book, chapter, fraction, textOffset);
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }

  Future<void> _saveReadingPosition(
    Book book,
    BookChapter chapter,
    double fraction,
    int? textOffset,
  ) async {
    final key = 'books_shelf:${book.id}';
    if (await isPrivateBook(book.id)) {
      if (!vault.unlocked) return;
      final raw = await vault.readStrict(key);
      if (raw is! Map) {
        await saveBook(
          book,
          last: chapter,
          position: fraction,
          textOffset: textOffset,
        );
        return;
      }
      await vault.write(key, {
        ...raw,
        'last': chapter.id,
        'position': fraction,
        'textOffset': textOffset,
        'updated': DateTime.now().millisecondsSinceEpoch,
      });
      return;
    }
    await db.atomic(() async {
      final existing = await db.rows('SELECT key FROM app_meta WHERE key=?', [
        key,
      ]);
      if (existing.isEmpty) {
        await saveBook(
          book,
          last: chapter,
          position: fraction,
          textOffset: textOffset,
        );
        return;
      }
      await db.customStatement(
        "UPDATE app_meta SET value=json_set(value, '\$.last', ?, "
        "'\$.position', ?, '\$.textOffset', ?, '\$.updated', ?) WHERE key=?",
        [
          chapter.id,
          fraction,
          textOffset,
          DateTime.now().millisecondsSinceEpoch,
          key,
        ],
      );
    }, tables: {'app_meta'});
  }

  /// Clear resume state while retaining shelf membership and offline content.
  Future<void> clearHistory(Iterable<Book> books) async {
    await vault.ensureLoaded();
    for (final book in books) {
      await db.atomic(
        () async {
          final key = 'books_shelf:${book.id}';
          final private = vault.isPrivate(book.id);
          if (private && !vault.unlocked) return;
          final raw = private ? await vault.readStrict(key) : await read(key);
          if (raw is! Map) return;
          final next = {
            ...raw,
            'last': null,
            'position': 0,
            'textOffset': null,
          };
          if (private) {
            await vault.write(key, next);
            await vault.delete('rich_position_${book.id}');
          } else {
            await write(key, next);
            await db.write('DELETE FROM app_meta WHERE key=?', [
              'rich_position_${book.id}',
            ]);
          }
        },
        tables: {'app_meta'},
        metadataDomains: {MetadataDomain.books},
      );
    }
  }

  Future<void> saveRichPosition(
    Book book,
    BookChapter chapter, {
    required int index,
    required bool horizontal,
    required int verticalPage,
    int? sourceOffset,
    PdfReadingAnchor? pdfAnchor,
    required double offset,
    required double fraction,
  }) async {
    if (await entry(book) == null) return;
    await vault.ensureLoaded();
    await db.atomic(
      () async {
        final private = vault.isPrivate(book.id);
        if (private && !vault.unlocked) return;
        final position = <String, Object?>{
          'index': index,
          'horizontal': horizontal,
          'verticalPage': verticalPage,
          'sourceOffset': ?sourceOffset,
          'pdfAnchor': ?pdfAnchor?.toJson(),
          'offset': offset,
        };
        if (private) {
          await vault.write('rich_position_${book.id}', position);
        } else {
          await write('rich_position_${book.id}', position);
        }
        await saveBook(book, last: chapter, position: fraction);
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }

  Future<void> updateFollowedChapters(Book book, List<BookChapter> fresh) =>
      updateShelfChapters(book, fresh, followedOnly: true);

  Future<BookCatalogWindow?> updateShelfChapters(
    Book book,
    List<BookChapter> fresh, {
    bool followedOnly = false,
    String? catalogRevision,
  }) async {
    final key = 'books_shelf:${book.id}';
    await vault.ensureLoaded();
    return db.atomic(
      () async {
        final private = vault.isPrivate(book.id);
        if (private && !vault.unlocked) return null;
        final raw = private ? await vault.readStrict(key) : await read(key);
        if (raw is! Map || (followedOnly && raw['following'] != true)) {
          return null;
        }
        final previous = _entry(raw);
        final tail = previous.chapters.lastOrNull;
        final boundary = fresh.indexWhere((chapter) => chapter.id == tail?.id);
        final known = previous.chapters.map((chapter) => chapter.id).toSet();
        final added = boundary < 0
            ? 0
            : fresh
                  .skip(boundary + 1)
                  .where((chapter) => !known.contains(chapter.id))
                  .length;
        final window = await _chapterWindow(book, fresh, raw, preserve: true);
        final next = <String, Object?>{
          ...raw,
          'chapters': window.chapters
              .map((chapter) => chapter.toJson())
              .toList(),
          'catalogRevision': ?catalogRevision,
          'catalogOmitted': window.omitted == 0 && catalogRevision == null
              ? previous.catalogOmitted
              : window.omitted,
          'newChapters': previous.newChapters + added,
          if (added > 0)
            'chapterUpdatedAt': DateTime.now().millisecondsSinceEpoch,
        };
        if (private) {
          await vault.write(key, next);
        } else {
          await write(key, next);
        }
        return window;
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }

  Future<BookCatalogWindow> _chapterWindow(
    Book book,
    List<BookChapter> chapters,
    Object? raw, {
    required bool preserve,
    bool complete = false,
    BookChapter? last,
  }) async {
    final old = raw is Map ? _entry(raw).chapters : <BookChapter>[];
    final lastId = last?.id ?? (raw is Map ? raw['last'] as String? : null);
    final plan = BookDownloadPlan.fromJson(
      await readBookValue(book, 'books_download:${book.id}'),
    );
    final pending =
        plan?.chapterIds ??
        (plan == null
            ? <String>[]
            : old
                  .skip(plan.first - 1)
                  .take(plan.last - plan.first + 1)
                  .map((c) => c.id)
                  .toList());
    final protected = {
      ...await savedText(book),
      ...await savedImages(book),
      ...await provenChapters('audio', book),
      ...pending,
      ?lastId,
    };
    return BookCatalogWindow(
      old,
      chapters,
      preserveOld: preserve,
      last:
          last ??
          [...chapters, ...old].where((c) => c.id == lastId).firstOrNull,
      protectedIds: protected,
      complete: complete,
    );
  }

  Future<void> saveProvenText(
    Book book,
    BookChapter chapter,
    String body,
    BookDownloadEvidence evidence,
    Future<void> Function() validate, {
    List<BookChapterSegment> segments = const [],
    Map<Uri, List<int>> illustrations = const {},
    void Function()? checkBeforeCommit,
  }) {
    if (!evidence.describes(book, chapter)) {
      throw const FormatException('离线内容与来源记录不一致');
    }
    if (illustrations.isNotEmpty) {
      final requested = segments
          .whereType<BookImageSegment>()
          .map((part) => part.address)
          .toSet();
      if (requested.length != illustrations.length ||
          !requested.containsAll(illustrations.keys) ||
          evidence.origin.sourceId != book.sourceId) {
        throw const FormatException('离线插图与章节来源不符');
      }
    }
    return _writeProven(
      'text',
      book,
      chapter,
      {
        'body': body,
        'evidence': evidence.toJson(),
        if (segments.isNotEmpty)
          'segments': _encodeSegments(segments, illustrations),
      },
      validate,
      labels: evidence,
      illustrations: illustrations,
      checkBeforeCommit: checkBeforeCommit,
    );
  }

  Future<ProvenBookText?> provenText(
    Book book,
    BookChapter chapter, {
    String? fingerprint,
  }) async {
    final value = await _readProven(
      'text',
      book,
      chapter,
      fingerprint: fingerprint,
    );
    return value == null ? null : _decodeProvenText(book, chapter, value);
  }

  ProvenBookText _decodeProvenText(Book book, BookChapter chapter, Map value) {
    if (value['body'] is! String) throw const FormatException('离线内容来源记录损坏');
    final evidence = BookDownloadEvidence.fromJson(value['evidence']);
    if (!evidence.describes(book, chapter)) {
      throw const FormatException('离线内容与来源记录不一致');
    }
    final rawSegments = value['segments'];
    if (rawSegments != null &&
        (rawSegments is! List || rawSegments.length > 5000)) {
      throw const FormatException('离线图文来源记录损坏');
    }
    final segments = _decodeSegments(rawSegments as List? ?? const []);
    return ProvenBookText(value['body'] as String, evidence, segments);
  }

  Future<void> saveProvenAudio(
    Book book,
    BookChapter chapter,
    String directory,
    BookDownloadEvidence evidence,
    Future<void> Function() validate,
  ) {
    if (!evidence.describes(book, chapter) ||
        !_validAudioDirectory(book, chapter, directory)) {
      throw const FormatException('离线音频与来源记录不一致');
    }
    return _writeProven('audio', book, chapter, {
      'directory': directory,
      'evidence': evidence.toJson(),
    }, validate);
  }

  Future<ProvenBookAudio?> provenAudio(Book book, BookChapter chapter) async {
    final value = await _readProven('audio', book, chapter);
    if (value == null) return null;
    final directory = value['directory'];
    if (directory is! String ||
        !_validAudioDirectory(book, chapter, directory)) {
      throw const FormatException('离线音频来源记录损坏');
    }
    final evidence = BookDownloadEvidence.fromJson(value['evidence']);
    if (!evidence.describes(book, chapter)) {
      throw const FormatException('离线音频与来源记录不一致');
    }
    return ProvenBookAudio(directory, evidence);
  }

  bool _validAudioDirectory(Book book, BookChapter chapter, String directory) =>
      RegExp(
        r'^v2-[a-f0-9]{64}-[a-f0-9]{64}-[a-zA-Z0-9_-]+$',
      ).hasMatch(directory) &&
      directory.startsWith('v2-${book.id}-${chapter.id}-');

  Future<Set<String>> provenChapters(String type, Book book) =>
      bookValueSuffixes(book, 'books_proven_${type}_current:${book.id}:');

  Future<String?> provenTextFingerprint(Book book, BookChapter chapter) async {
    final pointer = await readBookValue(
      book,
      _provenPointer('text', book, chapter),
    );
    if (pointer == null) return null;
    return _textFingerprint(pointer);
  }

  Future<Map<String, String>> provenTextFingerprints(Book book) async {
    final prefix = 'books_proven_text_current:${book.id}:';
    if (await isPrivateBook(book.id)) {
      if (!vault.unlocked) throw const VaultLockedException();
      final chapterIds = await provenChapters('text', book);
      return {
        for (final id in chapterIds)
          id: _textFingerprint(await vault.readStrict('$prefix$id')),
      };
    }
    final rows = await db.rows(
      'SELECT key,value FROM app_meta WHERE key GLOB ?',
      ['$prefix*'],
    );
    return {
      for (final row in rows)
        (row['key'] as String).substring(prefix.length): _textFingerprint(
          jsonDecode(row['value'] as String),
        ),
    };
  }

  static final _proofHash = RegExp(r'^[a-f0-9]{64}$');

  String _textFingerprint(Object? pointer) {
    if (pointer case {
      'hash': final String hash,
    } when _proofHash.hasMatch(hash)) {
      return hash;
    }
    throw const FormatException('离线内容来源记录损坏');
  }

  Future<void> clearProvenAudio(Book book, {BookChapter? chapter}) async {
    final suffix = chapter == null ? '*' : '${chapter.id}*';
    if (await isPrivateBook(book.id)) {
      for (final type in ['current', 'record']) {
        await vault.deletePrefix('books_proven_audio_$type:${book.id}:$suffix');
      }
      return;
    }
    await db.atomic(() async {
      for (final type in ['current', 'record']) {
        await db.write('DELETE FROM app_meta WHERE key GLOB ?', [
          'books_proven_audio_$type:${book.id}:$suffix',
        ]);
      }
    }, tables: {'app_meta'});
  }

  String _textKey(Book book, BookChapter chapter) =>
      'books_text:${book.id}:${chapter.id}';

  Future<String?> text(Book book, BookChapter chapter) async {
    if (await isPrivateBook(book.id)) {
      if (!vault.unlocked) return null;
      return await vault.read(_textKey(book, chapter)) as String?;
    }
    return await read(_textKey(book, chapter)) as String?;
  }

  Future<String?> readingCache(
    Book book,
    BookChapter chapter, {
    void Function(String)? onContentTitle,
  }) => _readingCache(book, chapter, onContentTitle);

  Future<void> cacheReading(
    Book book,
    BookChapter chapter,
    String text, {
    void Function()? validate,
  }) => _cacheReading(book, chapter, text, validate: validate);

  Future<void> clearReadingCache([Book? book]) => db.atomic(() async {
    await db.customStatement('DELETE FROM app_meta WHERE key GLOB ?', [
      book == null ? 'books_read_cache:*' : 'books_read_cache:${book.id}:*',
    ]);
    await db.customStatement('DELETE FROM app_meta WHERE key GLOB ?', [
      book == null ? 'books_image_cache:*' : 'books_image_cache:${book.id}:*',
    ]);
    await db.customStatement('DELETE FROM app_meta WHERE key GLOB ?', [
      book == null ? 'books_mixed_cache:*' : 'books_mixed_cache:${book.id}:*',
    ]);
  }, tables: {'app_meta'});

  String _mixedKey(Book book, BookChapter chapter) =>
      'books_mixed_cache:${book.id}:${chapter.id}';

  Future<List<BookChapterSegment>> mixedReading(
    Book book,
    BookChapter chapter,
  ) async {
    if (await isPrivateBook(book.id)) return const [];
    final raw = await read(_mixedKey(book, chapter));
    if (raw is! List) return const [];
    try {
      return _decodeSegments(raw);
    } on FormatException {
      return const [];
    } on TypeError {
      return const [];
    }
  }

  Future<void> cacheMixedReading(
    Book book,
    BookChapter chapter,
    List<BookChapterSegment> parts, {
    void Function()? validate,
  }) async {
    if (await isPrivateBook(book.id)) return;
    final value = jsonEncode([for (final part in parts) part.toJson()]);
    if (utf8.encode(value).length > 512 * 1024) return;
    await db.atomic(() async {
      if (vault.isPrivate(book.id)) return;
      validate?.call();
      await db.customStatement(
        'INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)',
        [_mixedKey(book, chapter), value],
      );
      final rows = await db.rows(
        "SELECT key,length(CAST(value AS BLOB)) AS bytes FROM app_meta "
        "WHERE key GLOB 'books_mixed_cache:*' ORDER BY rowid DESC",
      );
      var used = 0;
      for (final row in rows) {
        used += row['bytes'] as int;
        if (used > 24 * 1024 * 1024) {
          await db.customStatement('DELETE FROM app_meta WHERE key=?', [
            row['key'],
          ]);
        }
      }
      validate?.call();
    }, tables: {'app_meta'});
  }

  Future<void> removeFromShelf(Book book, {required bool clearOffline}) =>
      BookStoreShelfActions(
        this,
      ).removeFromShelf(book, clearOffline: clearOffline);
  Future<void> deleteBook(Book book, {required bool clearOffline}) =>
      BookStoreShelfActions(this).deleteBook(book, clearOffline: clearOffline);
  Future<List<BookShelfEntry>> detachedShelf({bool private = false}) =>
      BookStoreShelfActions(this).detachedShelf(private: private);
  Future<void> moveToVault(Book book) =>
      BookStoreShelfActions(this).moveToVault(book);
  Future<void> moveOutOfVault(Book book) =>
      BookStoreShelfActions(this).moveOutOfVault(book);
  Future<List<int>?> readingImage(Book book, Uri image) =>
      BookStoreImages(this).readingImage(book, image);
  Future<void> cacheReadingImage(
    Book book,
    Uri image,
    List<int> bytes, {
    void Function()? validate,
  }) => BookStoreImages(
    this,
  ).cacheReadingImage(book, image, bytes, validate: validate);
  Future<List<Uri>?> offlineImageAddresses(Book book, BookChapter chapter) =>
      BookStoreImages(this).offlineImageAddresses(book, chapter);
  Future<List<int>?> offlineImageBytes(
    Book book,
    BookChapter chapter,
    Uri image,
  ) => BookStoreImages(this).offlineImageBytes(book, chapter, image);
  Future<Map<Uri, List<int>>?> offlineImages(Book book, BookChapter chapter) =>
      BookStoreImages(this).offlineImages(book, chapter);
  Future<void> saveOfflineImages(
    Book book,
    BookChapter chapter,
    Map<Uri, List<int>> images,
    Future<void> Function() validate,
  ) => BookStoreImages(this).saveOfflineImages(book, chapter, images, validate);
  Future<Set<String>> savedImages(Book book) =>
      BookStoreImages(this).savedImages(book);
  Future<void> deleteImages(Book book, BookChapter chapter) =>
      BookStoreImages(this).deleteImages(book, chapter);
  Future<void> saveText(Book book, BookChapter chapter, String text) =>
      BookStoreOffline(this).saveText(book, chapter, text);
  Future<void> saveTexts(Book book, Map<BookChapter, String> contents) =>
      BookStoreOffline(this).saveTexts(book, contents);
  Future<List<Map>> annotations(Book book, {String? editionScope}) =>
      BookStoreOffline(this).annotations(book, editionScope: editionScope);
  Future<void> addAnnotation(
    Book book,
    Map<String, Object?> entry, {
    String? editionScope,
    bool Function()? allowed,
  }) => BookStoreOffline(
    this,
  ).addAnnotation(book, entry, editionScope: editionScope, allowed: allowed);
  Future<void> deleteAnnotation(Book book, String id, {String? editionScope}) =>
      BookStoreOffline(
        this,
      ).deleteAnnotation(book, id, editionScope: editionScope);
  Future<void> removeLocal(Book book) =>
      BookStoreOffline(this).removeLocal(book);
  Future<Set<String>> savedText(Book book) =>
      BookStoreOffline(this).savedText(book);
  Future<void> deleteText(Book book, BookChapter chapter) =>
      BookStoreOffline(this).deleteText(book, chapter);
  Future<void> clearOffline(Book book) =>
      BookStoreOffline(this).clearOffline(book);
}

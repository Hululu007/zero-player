import 'package:flutter/services.dart';

import '../../../core/channel_profile.dart';
import '../data/awesome_zhuiju_index.dart';
import '../data/catalog_parser.dart';
import '../data/source_identity_store.dart';
import '../data/source_preferences.dart';
import '../data/source_repository.dart';
import '../domain/video_source.dart';

final class BuiltinSources {
  const BuiltinSources(this.repository);
  final SourceRepository repository;
  static final origin = Uri.parse(
    'https://github.com/LibreSpark/LibreTV/discussions/652#builtin',
  );
  static const _legacy = [
    awesomeZhuijuBuiltin,
    'https://raw.githubusercontent.com/ZhaoYunxiong/MaccmsResources/main/Site.json',
    'https://raw.githubusercontent.com/ZhaoYunxiong/MaccmsResources/main/R18.json',
  ];

  static bool _legacySubscription(Map<String, Object?> row) =>
      _legacy.contains(row['url']) &&
      (row['url'] == awesomeZhuijuBuiltin ||
          row['name'].toString().startsWith('MaccmsResources · '));

  static bool isBuiltin(Map<String, Object?> row) =>
      row['url'] == origin.toString() || _legacySubscription(row);

  Future<void> initialize({bool restore = false}) async {
    final text = await rootBundle.loadString('$channelAsset.video.json');
    final catalog = const JsonSourceCatalogParser().parse(text, origin);
    if (catalog.diagnostics.isNotEmpty ||
        catalog.sources.isEmpty ||
        catalog.sources.any((s) => s.classification == 'adult')) {
      throw const FormatException('内置影视清单无效');
    }
    final db = repository.db;
    final id = stableId('$origin');
    final manual = <String>{};
    await db.atomic(() async {
      if (restore) repository.authorize?.call();
      final existing = await repository.subscriptions();
      final current = existing.where((r) => r['id'] == id).firstOrNull;
      final retired = existing.where(_legacySubscription);
      if (!restore &&
          retired.isEmpty &&
          current?['snapshot'] == text &&
          current?['paused'] == 1) {
        return;
      }
      final identities = SourceIdentityStore(db);
      await identities.consolidate();
      manual.addAll(
        (await db.rows(
          'SELECT id FROM sources WHERE manual=1',
        )).map((s) => s['id'] as String),
      );
      // Detach old built-in subscriptions only. Other memberships, manual
      // sources, overrides, content evidence and history keep their IDs.
      final previous = await db.rows(
        'SELECT source_id FROM source_memberships WHERE subscription_id IN (?,?,?,?)',
        [id, ..._legacy.map(stableId)],
      );
      for (final row in retired) {
        await repository.removeSubscription(row['id'] as String);
      }
      await repository.applySubscription(
        origin,
        '内置点播渠道',
        text,
        catalog.sources,
        initialEnabled: {
          for (final s in catalog.sources) '${s.endpoint}': s.requestedEnabled,
        },
        deduplicateSources: false,
      );
      await repository.pauseSubscription(id, true);
      for (final row in previous) {
        await db.customStatement(
          '''UPDATE source_overrides SET enabled=0
          WHERE source_id=? AND source_id IN (SELECT id FROM sources WHERE manual=0)
          AND NOT EXISTS (SELECT 1 FROM source_memberships m WHERE m.source_id=source_overrides.source_id)''',
          [row['source_id']],
        );
      }
      if (restore) {
        for (final enabled in [true, false]) {
          await repository.batch(
            [
              for (final s in catalog.sources)
                if (s.requestedEnabled == enabled)
                  await identities.resolve(s.kind.name, s.endpoint),
            ],
            enabled: enabled,
            suppressed: false,
            deduplicateSources: false,
          );
        }
      }
      await db.customStatement(
        "INSERT OR REPLACE INTO app_meta VALUES('builtin_sources',?)",
        ['4:$channelProfile'],
      );
    }, tables: SourceRepository.tables);
    await repository.applyVerifiedContentLabels();
    await SourcePreferences(
      repository.db,
    ).seedDefaults(await repository.all(includeSuppressed: true));
    await repository.deduplicate(preferred: manual);
  }
}

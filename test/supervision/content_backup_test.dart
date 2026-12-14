import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/persistence/installation_metadata.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/catalog/domain/catalog_item.dart';
import 'package:zero_player/features/library/data/history_repository.dart';
import 'package:zero_player/features/settings/data/backup_service.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';
import '../../test_support/supervision_fixture.dart';

void main() {
  test(
    'ordinary backup excludes private reading records and authorization data',
    _verifyBackupPrivacy,
  );

  test(
    'ordinary backup round-trips an existing web home source',
    _verifyWebHomeBackup,
  );

  test(
    'restored history retains content labels and applies current policy',
    () async {
      final original = SupervisionFixture(), restored = SupervisionFixture();
      try {
        await original.load();
        await restored.load();
        final source = await original.sources.saveManual(
          '普通来源',
          Uri.parse('https://example.org/api'),
        );
        final history = HistoryRepository(original.db);
        final episode = Episode(
          '1',
          Uri.parse('https://example.org/movie.mp4'),
        );
        for (final (id, category) in [('normal', '剧情'), ('adult', '韩国伦理')]) {
          await history.save(
            CatalogItem(
              sourceId: source,
              id: id,
              title: '电影',
              category: category,
            ),
            PlayLine('main', [episode]),
            episode,
            const Duration(seconds: 10),
            const Duration(minutes: 2),
          );
        }
        final text = await BackupService(original.db).export();
        await restored.db.write('INSERT INTO app_meta(key,value) VALUES(?,?)', [
          'content_label:$source:normal',
          jsonEncode({'title': '旧标签', 'category': '成人'}),
        ]);
        final backup = BackupService(restored.db);
        await backup.restore(await backup.preview(text));
        await restored.settings.load();
        await restored.sources.all();
        final visible = HistoryRepository(restored.db, policy: restored.policy);
        expect((await visible.all()).map((e) => e.remoteId), ['normal']);
        await restored.configure();
        expect((await visible.recentWorks()).map((e) => e.remoteId), [
          'normal',
        ]);
        expect(
          (await restored.db.rows('SELECT id FROM watch_history')).length,
          2,
        );
      } finally {
        await original.close();
        await restored.close();
      }
    },
  );

  test('malformed history classification is rejected before restore', () async {
    final fixture = SupervisionFixture();
    try {
      await fixture.load();
      final backup = BackupService(fixture.db);
      final data = jsonDecode(await backup.export()) as Map;
      data['tables']['app_meta'] = [
        {
          'key': 'content_label:source:id',
          'value': '{"title":"电影","category":42}',
        },
      ];
      await expectLater(
        backup.preview(jsonEncode(data)),
        throwsFormatException,
      );
    } finally {
      await fixture.close();
    }
  });
}

Future<void> _verifyWebHomeBackup() async {
  final original = SupervisionFixture(), restored = SupervisionFixture();
  addTearDown(original.close);
  addTearDown(restored.close);
  await original.load();
  await restored.load();
  final endpoint = Uri.parse('https://example.org/library');
  final source = await original.sources.saveManual(
    '网页来源',
    endpoint,
    enabled: false,
    classification: 'general',
    kind: 'webHome',
  );
  final exported = await BackupService(original.db).export();
  final backup = BackupService(restored.db);
  await backup.restore(await backup.preview(exported));
  final saved = (await restored.sources.all()).singleWhere(
    (item) => item.id == source,
  );
  expect(saved.endpoint, endpoint);
  expect(saved.kind, 'webHome');
  expect(saved.classification, 'general');
  expect(saved.enabled, isFalse);
}

Future<void> _verifyBackupPrivacy() async {
  final fixture = SupervisionFixture();
  addTearDown(fixture.close);
  await fixture.load();
  const payload = 'private-work-and-credential-fixture';
  const sensitive = [
    installationAccessKey,
    ExternalSharingPolicy.storageKey,
    'reader-model-secret:fixture',
    'books_variants:fixture:reading:revision:annotations',
    '${BookVault.dataPrefix}books_variants:fixture:archive:editions',
  ];
  for (final key in sensitive) {
    await fixture.db.write(
      'INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)',
      [key, jsonEncode(payload)],
    );
  }
  final output = await BackupService(fixture.db).export();
  expect(output, isNot(contains(payload)));
  for (final key in sensitive) {
    expect(output, isNot(contains(key)));
  }
}

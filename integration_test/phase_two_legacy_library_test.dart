import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/app/application_bootstrap.dart';
import 'package:zero_player/app/shell.dart';
import 'package:zero_player/core/persistence/schema.dart';

const _fixtureSource = 'fixture-source';
const _fixtureDownload = 'fixture-download';
const _fixtureWatch = 'fixture-watch';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  for (final version in [1, 2]) {
    testWidgets(
      'legacy v$version upgrades and its original snapshot can be restored',
      (tester) async {
        final fixture = await _LegacyFixture.create(version);
        addTearDown(fixture.delete);
        final original = await fixture.digest(fixture.backup);
        final app = _Startup(fixture.root);
        try {
          await app.mount(tester);
          await _waitFor(tester, find.byType(AppShell));
          await _expectUpgraded(app.services!, version);
          expect(_location(tester), '/');
          expect(tester.takeException(), isNull);
        } finally {
          await app.close(tester);
        }
        expect(await fixture.digest(fixture.backup), original);
        expect(await fixture.digest(fixture.database), isNot(original));
        // Only the disposable working copy is overwritten, after all handles close.
        await fixture.backup.copy(fixture.database.path);
        expect(await fixture.digest(fixture.database), original);
        fixture.expectOriginal();
      },
    );
  }

  testWidgets('failed migration rolls back and the startup retry recovers', (
    tester,
  ) async {
    final fixture = await _LegacyFixture.create(1, failUpgrade: true);
    addTearDown(fixture.delete);
    final app = _Startup(fixture.root);
    try {
      await app.mount(tester);
      final retry = find.widgetWithText(FilledButton, '重试');
      await _waitFor(tester, retry);
      expect(app.services, isNull);
      fixture.expectOriginal(injectedFailure: true);
      final beforeRetry = sqlite3.open(fixture.database.path);
      try {
        beforeRetry.execute('DROP TRIGGER fixture_block_upgrade');
      } finally {
        beforeRetry.close();
      }
      await tester.tap(retry);
      await _waitFor(tester, find.byType(AppShell));
      await _expectUpgraded(app.services!, 1);
      expect(_location(tester), '/');
      expect(tester.takeException(), isNull);
    } finally {
      await app.close(tester);
    }
  });
}

Future<void> _expectUpgraded(AppServices services, int oldVersion) async {
  final db = services.db;
  expect((await db.rows('PRAGMA user_version')).single['user_version'], 3);
  expect(services.settings.value.appHome, '/');
  expect(services.settings.value.homeChannel, oldVersion == 1 ? '' : 'drama');
  expect(services.settings.value.theme, 'dark');
  expect(services.settings.value.filterAdult, isTrue);
  expect(services.installationAccess.introductionSeen, isTrue);
  expect(
    await db.rows('SELECT name, homepage FROM sources WHERE id=?', [
      _fixtureSource,
    ]),
    [
      {'name': '历史片源', 'homepage': null},
    ],
  );
  expect(
    await db.rows('SELECT position_ms FROM watch_history WHERE id=?', [
      _fixtureWatch,
    ]),
    [
      {'position_ms': 12034},
    ],
  );
  expect(
    await db.rows('SELECT status, completed, bytes FROM downloads WHERE id=?', [
      _fixtureDownload,
    ]),
    [
      {'status': 'paused', 'completed': 3, 'bytes': 2048},
    ],
  );
  expect(await db.rows('PRAGMA foreign_key_check'), isEmpty);
}

String _location(WidgetTester tester) =>
    GoRouter.of(tester.element(find.byType(AppShell))).state.uri.path;

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final stopwatch = Stopwatch()..start();
  while (finder.evaluate().isEmpty &&
      stopwatch.elapsed < const Duration(seconds: 35)) {
    await tester.pump(const Duration(milliseconds: 100));
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  expect(finder, findsOneWidget);
  await tester.pumpAndSettle();
}

final class _Startup {
  _Startup(this.root);
  final Directory root;
  AppServices? services;

  Future<void> mount(WidgetTester tester) => tester.pumpWidget(
    ApplicationBootstrap(
      createServices: () async =>
          services = await AppServices.create(dataDirectory: root),
    ),
  );

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await services?.close();
    await tester.pumpAndSettle();
  }
}

final class _LegacyFixture {
  _LegacyFixture(this.root, this.version);
  final Directory root;
  final int version;
  File get backup => File('${root.path}/before-upgrade.sqlite');
  File get database => File('${root.path}/zero-player.sqlite');

  static Future<_LegacyFixture> create(
    int version, {
    bool failUpgrade = false,
  }) async {
    final fixture = _LegacyFixture(
      await Directory.systemTemp.createTemp('zero-player-legacy-v$version-'),
      version,
    );
    try {
      fixture._writeLegacySchema(failUpgrade);
      await fixture.backup.copy(fixture.database.path);
      return fixture;
    } catch (_) {
      await fixture.delete();
      rethrow;
    }
  }

  void _writeLegacySchema(bool failUpgrade) {
    final raw = sqlite3.open(backup.path);
    try {
      for (final statement in schemaStatements) {
        if (version == 1 && statement.contains('app_meta') && !failUpgrade) {
          continue;
        }
        // v2 is the published v0.0.1 layout. v1 precedes its four column additions.
        raw.execute(
          version == 2
              ? statement
              : statement
                    .replaceAll(',\n    site_title TEXT, homepage TEXT', '')
                    .replaceAll('latency_ms INTEGER, ', '')
                    .replaceAll(', work_json TEXT', ''),
        );
      }
      raw.execute('PRAGMA user_version = $version');
      for (final setting in <String, Object>{
        'theme': 'dark',
        'backgroundProbe': false,
        'recommendation': 'off',
        'bookSiteAutoCheck': false,
        'navigationGuideSeen': true,
        'startFullscreen': false,
        if (version == 2) 'homeChannel': 'drama',
      }.entries) {
        raw.execute('INSERT INTO settings VALUES (?, ?)', [
          setting.key,
          jsonEncode(setting.value),
        ]);
      }
      raw.execute(
        '''INSERT INTO sources(id, name, endpoint, kind, manual)
        VALUES (?, '历史片源', 'https://legacy-fixture.invalid/cms', 'cms', 1)''',
        [_fixtureSource],
      );
      raw.execute(
        '''INSERT INTO watch_history
        (id, source_id, remote_id, title, line_name, episode_label, position_ms,
        duration_ms, updated_at) VALUES (?, ?, 'movie', '历史影片', '线路', '第1集',
        12034, 32000, 1)''',
        [_fixtureWatch, _fixtureSource],
      );
      raw.execute(
        '''INSERT INTO downloads (id, title, url, headers, status,
        completed, total, bytes, directory, created_at)
        VALUES (?, '历史下载', 'https://legacy-fixture.invalid/media', '{}',
        'running', 3, 5, 2048, ?, 1)''',
        [_fixtureDownload, root.path],
      );
      if (failUpgrade) {
        // The insert is the final step after the migration has changed columns.
        raw.execute(
          '''CREATE TRIGGER fixture_block_upgrade BEFORE INSERT ON app_meta
          BEGIN SELECT RAISE(ABORT, 'fixture interrupted upgrade'); END''',
        );
      }
    } finally {
      raw.close();
    }
  }

  void expectOriginal({bool injectedFailure = false}) {
    final raw = sqlite3.open(database.path, mode: OpenMode.readOnly);
    try {
      expect(raw.select('PRAGMA user_version').single['user_version'], version);
      for (final (table, column) in [
        ('sources', 'site_title'),
        ('sources', 'homepage'),
        ('source_health', 'latency_ms'),
        ('downloads', 'work_json'),
      ]) {
        expect(
          raw
              .select('PRAGMA table_info($table)')
              .any((row) => row['name'] == column),
          version == 2,
        );
      }
      expect(
        raw.select("SELECT * FROM settings WHERE key = 'appHome'"),
        isEmpty,
      );
      final hasMetadata = version == 2 || injectedFailure;
      expect(
        raw.select("SELECT name FROM sqlite_master WHERE name='app_meta'"),
        hasMetadata ? hasLength(1) : isEmpty,
      );
      if (hasMetadata) expect(raw.select('SELECT * FROM app_meta'), isEmpty);
      expect(raw.select('SELECT status, completed FROM downloads').single, {
        'status': 'running',
        'completed': 3,
      });
      expect(
        raw
            .select('SELECT position_ms FROM watch_history')
            .single['position_ms'],
        12034,
      );
      expect(
        raw.select('PRAGMA integrity_check').single['integrity_check'],
        'ok',
      );
    } finally {
      raw.close();
    }
  }

  Future<String> digest(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  Future<void> delete() async {
    await root.delete(recursive: true);
  }
}

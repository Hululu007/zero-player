import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/persistence/installation_metadata.dart';
import 'package:zero_player/core/persistence/schema.dart';
import 'package:zero_player/features/settings/application/settings_controller.dart';
import 'package:zero_player/features/settings/data/backup_service.dart';
import 'package:zero_player/features/settings/domain/settings_validation.dart';

void main() {
  late AppDatabase db;
  late SettingsController settings;

  setUp(() {
    db = AppDatabase.memory();
    settings = SettingsController(db);
  });
  tearDown(() async {
    await settings.close();
    await db.close();
  });

  test(
    'new installation starts at discovery with adult filtering enabled',
    () async {
      await settings.load();
      expect(settings.value.appHome, '/discover');
      expect(settings.value.filterAdult, isTrue);
      expect(await _hasDefaultMarker(db), isTrue);
      await settings.load();
      expect(settings.value.appHome, '/discover');
    },
  );

  for (final channel in ['', 'drama']) {
    test(
      'old current-schema library migrates to cinema with channel "$channel"',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'phase-two-home',
        );
        final file = File('${directory.path}/legacy.sqlite');
        final raw = sqlite3.open(file.path);
        for (final sql in schemaStatements) {
          raw.execute(sql);
        }
        raw.execute('PRAGMA user_version=3');
        // The empty case is a real old installation with no settings rows.
        if (channel.isNotEmpty) {
          raw.execute('INSERT INTO settings VALUES(?,?)', [
            'homeChannel',
            jsonEncode(channel),
          ]);
        }
        raw.close();
        final oldDb = AppDatabase(file);
        final oldSettings = SettingsController(oldDb);
        try {
          await oldSettings.load();
          expect(oldSettings.value.appHome, '/');
          expect(oldSettings.value.homeChannel, channel);
          expect(await _hasDefaultMarker(oldDb), isFalse);
          await oldSettings.load();
          expect(oldSettings.value.appHome, '/');
          await oldSettings.update({'appHome': '/reading'});
          await oldSettings.load();
          expect(oldSettings.value.appHome, '/reading');
          expect(oldSettings.value.homeChannel, channel);
        } finally {
          await oldSettings.close();
          await oldDb.close();
          await directory.delete(recursive: true);
        }
      },
    );
  }

  test('home choices persist separately from cinema preferences', () async {
    await settings.load();
    await settings.update({'homeChannel': 'drama', 'homeLayout': 'aggregate'});
    for (final home in appHomePaths) {
      await settings.update({'appHome': home});
      await settings.load();
      expect(settings.value.appHome, home);
      expect(settings.value.homeChannel, 'drama');
      expect(settings.value.homeLayout, 'aggregate');
      expect(UserSettings.fromMap(settings.value.toMap()).appHome, home);
    }
    expect(await _hasDefaultMarker(db), isFalse);
  });

  test(
    'invalid explicit values repair to discovery rather than legacy cinema',
    () async {
      for (final encoded in ['"/missing"', 'null', '123', 'not-json']) {
        await db.write('INSERT OR REPLACE INTO settings VALUES(?,?)', [
          'appHome',
          encoded,
        ]);
        await settings.load();
        expect(settings.value.appHome, '/discover');
        expect(
          (await db.rows('SELECT value FROM settings WHERE key=?', [
            'appHome',
          ])).single['value'],
          '"/discover"',
        );
      }
      expect(
        UserSettings.fromMap({'appHome': '/missing'}).appHome,
        '/discover',
      );
      await expectLater(
        settings.update({'appHome': '/missing'}),
        throwsFormatException,
      );
      expect(await _hasDefaultMarker(db), isTrue);
    },
  );

  test(
    'old backup preserves a deliberate local home including discovery',
    () async {
      await settings.load();
      final backup = BackupService(db);
      final text = _withoutHome(await backup.export());
      for (final home in ['/reading', '/discover']) {
        await settings.update({'appHome': home});
        await backup.restore(await backup.preview(text));
        await settings.load();
        expect(settings.value.appHome, home);
        expect(await _hasDefaultMarker(db), isFalse);
      }
    },
  );

  test(
    'old backup in an untouched new library adopts the old cinema default',
    () async {
      await settings.load();
      final backup = BackupService(db);
      final preview = await backup.preview(_withoutHome(await backup.export()));
      expect(settings.value.appHome, '/discover');
      expect(await _hasDefaultMarker(db), isTrue);
      await backup.restore(preview);
      await settings.load();
      expect(settings.value.appHome, '/');
      // A restore without a home is not an explicit reader choice.
      expect(await _hasDefaultMarker(db), isTrue);
      await backup.restore(preview);
      await settings.load();
      expect(settings.value.appHome, '/');
    },
  );

  test(
    'new backup transfers home but never the installation default marker',
    () async {
      await settings.load();
      final backup = BackupService(db);
      final encoded = jsonDecode(await backup.export()) as Map;
      final table = encoded['tables']['settings'] as List;
      table.singleWhere((row) => row['key'] == 'appHome')['value'] = '"/music"';
      expect(
        (encoded['tables']['app_meta'] as List).any(
          (row) => row['key'] == appHomeDefaultKey,
        ),
        isFalse,
      );
      final preview = await backup.preview(jsonEncode(encoded));
      expect(await _hasDefaultMarker(db), isTrue);
      await backup.restore(preview);
      await settings.load();
      expect(settings.value.appHome, '/music');
      expect(await _hasDefaultMarker(db), isFalse);
    },
  );

  test(
    'failed explicit choice and restore roll home and marker back together',
    () async {
      await settings.load();
      final backup = BackupService(db);
      final encoded = jsonDecode(await backup.export()) as Map;
      (encoded['tables']['settings'] as List).singleWhere(
        (row) => row['key'] == 'appHome',
      )['value'] = '"/reading"';
      final preview = await backup.preview(jsonEncode(encoded));
      await db.customStatement('''
      CREATE TRIGGER reject_home_choice BEFORE DELETE ON app_meta
      WHEN OLD.key = '$appHomeDefaultKey'
      BEGIN SELECT RAISE(ABORT, 'fixture write failure'); END
    ''');
      await expectLater(
        settings.update({'appHome': '/reading'}),
        throwsA(anything),
      );
      await expectLater(backup.restore(preview), throwsA(anything));
      await settings.load();
      expect(settings.value.appHome, '/discover');
      expect(await _hasDefaultMarker(db), isTrue);
      await db.customStatement('DROP TRIGGER reject_home_choice');
      await backup.restore(preview);
      await settings.load();
      expect(settings.value.appHome, '/reading');
      expect(await _hasDefaultMarker(db), isFalse);
    },
  );
}

Future<bool> _hasDefaultMarker(AppDatabase db) async => (await db.rows(
  'SELECT key FROM app_meta WHERE key=?',
  [appHomeDefaultKey],
)).isNotEmpty;

String _withoutHome(String text) {
  final encoded = jsonDecode(text) as Map;
  (encoded['tables']['settings'] as List).removeWhere(
    (row) => row['key'] == 'appHome',
  );
  return jsonEncode(encoded);
}

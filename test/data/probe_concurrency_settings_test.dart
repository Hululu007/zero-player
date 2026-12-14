import 'dart:convert';
import 'dart:async';
import 'package:zero_player/features/settings/domain/settings_validation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/settings/domain/book_parallelism.dart';
import 'package:zero_player/features/settings/domain/task_pool.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/settings/application/settings_controller.dart';
import 'package:zero_player/features/settings/data/backup_validation.dart';

void main() {
  test(
    'automatic work requires opt-in, persists and stops on revocation',
    () async {
      final db = AppDatabase.memory();
      final controller = SettingsController(db);
      addTearDown(() async {
        await controller.close();
        await db.close();
      });
      await controller.load();
      for (final key in automaticCheckSettings) {
        expect(controller.value.toMap()[key], isFalse, reason: key);
        expect(() => validateSetting(key, 1), throwsFormatException);
      }
      await controller.runAutomatic(
        (s) => s.radioAutoRefresh,
        (_) async => fail('disabled'),
      );
      await controller.update({
        'publicationAutoCheck': 2,
        for (final key in automaticCheckSettings) key: true,
      });
      await controller.load();
      for (final key in automaticCheckSettings) {
        expect(controller.value.toMap()[key], isTrue, reason: key);
      }
      expect(controller.value.limit(TaskPool.publicationAutoCheck), 2);
      final stopped = Completer<void>();
      final work = controller.runAutomatic((s) => s.radioAutoRefresh, (
        token,
      ) async {
        token.listen(stopped.complete);
        await stopped.future;
        token.check();
      });
      await controller.update({'liveAutoRefresh': false});
      expect(stopped.isCompleted, isFalse);
      await controller.update({'radioAutoRefresh': false});
      expect(stopped.isCompleted, isTrue);
      await work;
    },
  );

  test(
    'legacy values split once and independent limits survive reload and backup',
    () async {
      final db = AppDatabase.memory();
      final controller = SettingsController(db);
      addTearDown(() async {
        await controller.close();
        await db.close();
      });
      final legacy = {
        'text': 5,
        'audio': 2,
        'comic': 1,
        'editions': 7,
        'search': 4,
        'pages': 2,
        'images': 3,
        'origin': 5,
      };
      for (final entry in {
        'bookParallelism': legacy,
        'searchConcurrency': 3,
        'probeConcurrency': 6,
      }.entries) {
        await db.write(
          'INSERT OR REPLACE INTO settings(key,value) VALUES(?,?)',
          [entry.key, jsonEncode(entry.value)],
        );
      }
      await controller.load();
      final books = controller.value.bookParallelism;
      expect(books[BookPool.comicSearch], 4);
      expect(books[BookPool.audioPages], 2);
      expect(books[BookPool.aggregate], 7);
      expect(books[BookPool.fallback], 7);
      await controller.update({
        'searchConcurrency': 10,
        'probeConcurrency': 12,
        'musicSearch': 1,
        'bookParallelism': {
          ...books.toJson(),
          'search': 21,
          'fallback': 2,
          'comicPages': 5,
        },
      });
      await controller.load();
      final next = controller.value;
      expect(next.limit(TaskPool.cinemaSwitch), 3);
      expect(next.limit(TaskPool.cinemaDownloadFallback), 3);
      expect(next.limit(TaskPool.cinemaBackgroundProbe), 6);
      expect(next.limit(TaskPool.musicSearch), 1);
      expect(next.limit(TaskPool.musicMatch), 3);
      expect(next.bookParallelism[BookPool.search], 21);
      expect(next.bookParallelism[BookPool.comicSearch], 4);
      expect(next.bookParallelism[BookPool.comicPages], 5);
      expect(next.bookParallelism[BookPool.pages], 2);
      expect(next.bookParallelism[BookPool.aggregate], 7);
      expect(next.bookParallelism[BookPool.fallback], 2);
      for (final value in [legacy, next.bookParallelism.toJson()]) {
        validateBackupRecord('settings', {
          'key': 'bookParallelism',
          'value': jsonEncode(value),
        });
      }
      for (final task in TaskPool.values) {
        validateBackupRecord('settings', {
          'key': task.name,
          'value': jsonEncode(task.maximum),
        });
        await expectLater(
          controller.update({task.name: task.maximum + 1}),
          throwsFormatException,
        );
      }
      await expectLater(
        controller.update({
          'bookParallelism': {...legacy, 'unexpected': 1},
        }),
        throwsFormatException,
      );
    },
  );
  test(
    'independent concurrency defaults and existing choices survive persistence',
    () async {
      final db = AppDatabase.memory();
      final controller = SettingsController(db);
      addTearDown(() async {
        await controller.close();
        await db.close();
      });
      await controller.load();
      expect(controller.value.searchConcurrency, 8);
      expect(controller.value.probeConcurrency, 8);
      expect(controller.value.lineProbeConcurrency, 8);
      await controller.update({
        'searchConcurrency': 6,
        'probeConcurrency': 3,
        'lineProbeConcurrency': 16,
      });
      await controller.load();
      expect(controller.value.searchConcurrency, 6);
      expect(controller.value.probeConcurrency, 3);
      expect(controller.value.lineProbeConcurrency, 16);
      expect(
        UserSettings.fromMap({'probeConcurrency': 3}).lineProbeConcurrency,
        8,
      );
      for (final key in ['probeConcurrency', 'lineProbeConcurrency']) {
        validateBackupRecord('settings', {'key': key, 'value': '16'});
        for (final value in [0, 17]) {
          await expectLater(
            controller.update({key: value}),
            throwsFormatException,
          );
          expect(
            () => validateBackupRecord('settings', {
              'key': key,
              'value': '$value',
            }),
            throwsFormatException,
          );
        }
      }
    },
  );
}

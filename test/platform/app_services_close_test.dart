import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/domain/book.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a slow progress write completes before the database closes', () async {
    final directory = await Directory.systemTemp.createTemp('slow-shutdown');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/slow.sqlite');
    final db = AppDatabase(file);
    final services = AppServices.scoped(directory, db);
    services.addCloseHook(() async {
      await Future<void>.delayed(const Duration(milliseconds: 2100));
      await db.write(
        "INSERT INTO app_meta(key,value) VALUES('slow_progress','60')",
      );
    });
    await expectLater(services.close(), throwsA(isA<TimeoutException>()));
    final reopened = AppDatabase(file);
    addTearDown(reopened.close);
    expect(
      (await reopened.rows(
        "SELECT value FROM app_meta WHERE key='slow_progress'",
      )).single['value'],
      '60',
    );
  });

  test(
    'service shutdown runs hooks before database close and is idempotent',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'service-shutdown',
      );
      addTearDown(() => directory.delete(recursive: true));
      final db = AppDatabase.memory();
      final services = AppServices.scoped(directory, db);
      var calls = 0;
      services.addCloseHook(() async {
        calls++;
        await db.rows('SELECT * FROM settings');
      });
      final first = services.close();
      final second = services.close();
      expect(identical(first, second), isTrue);
      await first;
      expect(calls, 1);
      await expectLater(db.rows('SELECT * FROM settings'), throwsA(anything));
    },
  );

  test(
    'a shutdown hook failure still closes later resources and the database',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'service-shutdown-failure',
      );
      addTearDown(() => directory.delete(recursive: true));
      final db = AppDatabase.memory();
      final services = AppServices.scoped(directory, db);
      var secondCalled = false;
      services.addCloseHook(() async => throw StateError('player save failed'));
      services.addCloseHook(() async {
        secondCalled = true;
      });
      await expectLater(services.close(), throwsStateError);
      expect(secondCalled, isTrue);
      await expectLater(db.rows('SELECT * FROM settings'), throwsA(anything));
    },
  );

  _databaseAndSourceDrainTests();
}

void _databaseAndSourceDrainTests() {
  test(
    'file database drains a nested transaction rollback before closing',
    _drainRollback,
  );
  test(
    'file database lets its first query finish schema creation during close',
    _drainOpening,
  );
  test('shutdown drains the source policy load started by the shelf', () async {
    final directory = await Directory.systemTemp.createTemp('close-shelf-');
    addTearDown(() => directory.delete(recursive: true));
    final db = AppDatabase(File('${directory.path}/shelf.sqlite'));
    final services = AppServices.scoped(directory, db);
    final books = services.books;
    final entered = Completer<void>();
    final release = Completer<void>();
    final closingStarted = Completer<void>();
    books.beforeSourceRiskPublishForTesting = () async {
      entered.complete();
      await release.future;
    };
    books.sourceConfigurationChanges.addListener(() {
      if (books.closing && !closingStarted.isCompleted) {
        closingStarted.complete();
      }
    });
    final cancelled = expectLater(
      books.sources(BookKind.text),
      throwsA(isA<RequestCancelled>()),
    );
    await entered.future;
    final closing = services.close();
    try {
      await closingStarted.future;
      expect(await db.rows('SELECT 1 AS open'), isNotEmpty);
    } finally {
      release.complete();
      await closing;
    }
    await cancelled;
    await expectLater(db.rows('SELECT 1'), throwsStateError);
  });
  test(
    'shutdown can finish before the bundled source asset returns',
    _closeWhileReadingSourceAssets,
  );
}

Future<void> _closeWhileReadingSourceAssets() async {
  const asset = 'assets/catalogs/books/reviewed-domain-updates.json';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final requested = Completer<void>();
  final release = Completer<void>();
  rootBundle.evict(asset);
  messenger.setMockMessageHandler('flutter/assets', (message) async {
    if (message != null &&
        utf8.decode(Uint8List.sublistView(message)) == asset) {
      requested.complete();
      await release.future;
    }
    return messenger.delegate.send('flutter/assets', message) ??
        Future.value(null);
  });
  addTearDown(() {
    messenger.setMockMessageHandler('flutter/assets', null);
    rootBundle.evict(asset);
  });
  final directory = await Directory.systemTemp.createTemp('close-assets-');
  addTearDown(() => directory.delete(recursive: true));
  final db = AppDatabase(File('${directory.path}/shelf.sqlite'));
  final services = AppServices.scoped(directory, db);
  final cancelled = expectLater(
    services.books.sources(BookKind.text),
    throwsA(isA<RequestCancelled>()),
  );
  try {
    await requested.future.timeout(const Duration(seconds: 5));
    await services.close();
  } finally {
    release.complete();
  }
  await cancelled;
  await expectLater(db.rows('SELECT 1'), throwsStateError);
}

Future<void> _drainRollback() async {
  final directory = await Directory.systemTemp.createTemp('database-drain-');
  addTearDown(() => directory.delete(recursive: true));
  final file = File('${directory.path}/library.sqlite');
  final db = AppDatabase(file);
  final entered = Completer<void>();
  final release = Completer<void>();
  final transaction = db.transaction(() async {
    await db.write('INSERT INTO settings VALUES(?, ?)', ['day', '1']);
    entered.complete();
    await release.future;
    await db.transaction(
      () => db.write('INSERT INTO settings VALUES(?, ?)', ['night', '2']),
    );
    throw StateError('fixture rollback');
  });
  final rolledBack = expectLater(
    transaction,
    throwsA(
      isA<StateError>().having(
        (error) => error.message,
        'message',
        'fixture rollback',
      ),
    ),
  );
  await entered.future;
  final closing = db.close();
  var closed = false;
  final observed = closing.then((_) => closed = true);
  try {
    expect(identical(closing, db.close()), isTrue);
    await expectLater(db.rows('SELECT 1'), throwsStateError);
    expect(closed, isFalse);
  } finally {
    release.complete();
    await closing;
  }
  await observed;
  await rolledBack;

  final reopened = AppDatabase(file);
  try {
    expect(
      await reopened.rows(
        "SELECT key FROM settings WHERE key IN ('day', 'night')",
      ),
      isEmpty,
    );
  } finally {
    await reopened.close();
  }
}

Future<void> _drainOpening() async {
  final directory = await Directory.systemTemp.createTemp(
    'database-open-drain-',
  );
  addTearDown(() => directory.delete(recursive: true));
  final db = AppDatabase(File('${directory.path}/library.sqlite'));
  final opening = db.rows("SELECT value FROM settings WHERE key = 'appHome'");
  final closing = db.close();
  expect((await opening).single['value'], '"/discover"');
  await closing;
}

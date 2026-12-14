part of 'book_work_stage_tasks_test.dart';

Future<void> _measureStageHistory() async {
  final disk = await _StageDisk.open();
  final book = _stageScaleBook();
  final records = stageHistoryFixture(
    branch: '4' * 64,
    outlineChapter: 'first',
  );
  final encoded = utf8.encode(jsonEncode(records)).length;
  final key = BookWorkStageTasks.storageKey(book);
  await disk.services.books.store.writeBookValue(book, key, records);
  final id = stageHistoryTaskId(stageHistoryGroupCount - 1);
  final active = await disk.tasks.read(book, id, disk.token.check);
  expect(active.scope.range, (first: 9997, last: 10000, factsFrom: 9997));
  expect(await disk.tasks.publicBookIds(), {book.id});
  final edition = (branch: active.branchId, revision: active.head);
  expect(
    (await disk.tasks.resumable(book, edition, disk.token.check)).single.id,
    id,
  );
  final store = disk.services.books.store;
  expect(await store.read(key), records);

  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = counters);
  int queries() => PerformanceCounters.snapshot()['db.queries'] ?? 0;
  final began = queries();
  final warm = Stopwatch()..start();
  await disk.tasks.reserve(book, id, 9997, 1000, disk.token.check);
  warm.stop();
  final warmQueries = queries() - began;
  await disk.tasks.complete(book, id, 9997, disk.token.check);

  final beforeHot = queries();
  final hot = Stopwatch()..start();
  for (var i = 0; i < 24; i++) {
    final task = await disk.tasks.read(book, id, disk.token.check);
    expect(task.completed, {9997});
  }
  for (final number in [9998, 9999, 10000]) {
    await disk.tasks.reserve(book, id, number, 1000, disk.token.check);
    await disk.tasks.complete(book, id, number, disk.token.check);
  }
  hot.stop();
  final hotQueries = queries() - beforeHot;
  expect(await store.read(key), 2);
  final record = await store.read(
    BookWorkStageTasks.storageKey(book, taskId: id),
  );
  expect(record, isA<Map>());
  final activeBytes = utf8.encode(jsonEncode(record)).length;
  expect(activeBytes, lessThan(2000));
  expect(
    await store.read(
      BookWorkStageTasks.storageKey(book, taskId: stageHistoryTaskId(0)),
    ),
    records.first,
  );
  expect(
    (await disk.tasks.resumable(book, edition, disk.token.check)).single.id,
    id,
  );
  final list = Stopwatch()..start();
  expect(
    await disk.tasks.list(book, disk.token.check),
    hasLength(stageHistoryGroupCount),
  );
  list.stop();
  await disk.restart();
  final restored = await disk.tasks.read(book, id, disk.token.check);
  expect(restored.completed, {9997, 9998, 9999, 10000});
  expect(restored.usedCalls, 4);
  final earliest = await disk.tasks.read(
    book,
    stageHistoryTaskId(0),
    disk.token.check,
  );
  expect(earliest.completed, {
    for (var number = 1; number <= 12; number++) number,
  });
  expect(earliest.adopted?.branch, '4' * 64);
  debugPrintSynchronously(
    'ZP_STAGE_STORE_SCALE records=$stageHistoryGroupCount legacyBytes=$encoded '
    'warmMs=${warm.elapsedMilliseconds} warmQueries=$warmQueries '
    'hotOps=30 hotMs=${hot.elapsedMilliseconds} hotQueries=$hotQueries '
    'listMs=${list.elapsedMilliseconds} activeBytes=$activeBytes',
  );
}

Book _stageScaleBook() => Book(
  'stage-scale-fixture',
  BookKind.text,
  '阶段任务规模样书',
  '',
  Uri.parse('https://stage-scale-fixture.example/book'),
);

Future<void> _verifyStageConversionRollback({bool private = false}) async {
  final disk = await _StageDisk.open();
  final book = _stageScaleBook();
  final store = disk.services.books.store;
  final fixture = stageHistoryFixture(
    branch: '4' * 64,
    outlineChapter: 'first',
  );
  final records = [fixture.first, fixture.last];
  final key = BookWorkStageTasks.storageKey(book);
  final id = stageHistoryTaskId(stageHistoryGroupCount - 1);
  final activeKey = BookWorkStageTasks.storageKey(book, taskId: id);
  await store.writeBookValue(book, key, records);
  const password = 'fixture-scale-stage-vault';
  if (private) {
    await store.vault.create(password);
    await store.moveToVault(book);
    expect(await store.read(key), isNull);
  }
  await expectLater(
    store.db.transaction(() async {
      await disk.tasks.reserve(book, id, 9997, 1000, disk.token.check);
      expect(await store.readBookValue(book, key), 2);
      expect(await store.readBookValue(book, activeKey), isA<Map>());
      throw const RequestCancelled();
    }),
    throwsA(isA<RequestCancelled>()),
  );
  expect(await store.readBookValue(book, key), records);
  expect(await store.readBookValue(book, activeKey), isNull);
  expect(await disk.tasks.publicBookIds(), {if (!private) book.id});
  final retried = await disk.tasks.reserve(
    book,
    id,
    9997,
    1000,
    disk.token.check,
  );
  expect(retried.usedCalls, 1);
  expect(await disk.tasks.list(book, disk.token.check), hasLength(2));
  if (private) {
    expect(await store.read(activeKey), isNull);
    store.vault.lock();
    expect(await disk.tasks.list(book, disk.token.check), isEmpty);
    expect(await store.vault.unlock(password), isTrue);
    await store.moveOutOfVault(book);
    expect((await disk.tasks.read(book, id, disk.token.check)).usedCalls, 1);
  }
}

Future<void> _verifyStageConversionDiskFull() async {
  final disk = await _StageDisk.open();
  final book = _stageScaleBook();
  final store = disk.services.books.store;
  final db = store.db;
  final legacy = stageHistoryFixture(branch: '4' * 64, outlineChapter: 'first');
  final key = BookWorkStageTasks.storageKey(book);
  final id = stageHistoryTaskId(stageHistoryGroupCount - 1);
  await store.writeBookValue(book, key, legacy);
  await db.customStatement('VACUUM');
  final pages =
      (await db.rows('PRAGMA page_count')).single['page_count'] as int;
  final cap = (await db.rows('PRAGMA max_page_count = $pages')).single;
  expect(cap['max_page_count'], pages);
  try {
    await expectLater(
      disk.tasks.reserve(book, id, 9997, 1000, disk.token.check),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('磁盘空间不足'),
        ),
      ),
    );
    expect(await store.read(key), legacy);
    expect(
      await store.read(BookWorkStageTasks.storageKey(book, taskId: id)),
      isNull,
    );
    expect((await disk.tasks.read(book, id, disk.token.check)).usedCalls, 0);
  } finally {
    await db.rows('PRAGMA max_page_count = ${pages + 512}');
  }
  final resumed = await disk.tasks.reserve(
    book,
    id,
    9997,
    1000,
    disk.token.check,
  );
  expect(resumed.usedCalls, 1);
  expect(
    await disk.tasks.list(book, disk.token.check),
    hasLength(stageHistoryGroupCount),
  );
}

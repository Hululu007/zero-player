import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';

import '../../test_support/book_work_continuity_fixture.dart';
import '../../test_support/book_work_deep_branch_fixture.dart';
import '../../test_support/book_work_stage_fixture.dart';
import '../../test_support/mobile_app_fixture.dart';

const _first = deepWorkFirstEdit + deepWorkEditCount;
const _batchSize = 12;
const _batches = 3;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'three 12-chapter adoptions on a 10,000-chapter book keep the same history across reopen',
    _adoptAcrossReopen,
    timeout: const Timeout(Duration(minutes: 5)),
  );
  test(
    'multi-chapter fork keeps its original basis and rolls back cancellation after the writes',
    _verifyHistoricalAdoption,
  );
}

Future<void> _adoptAcrossReopen() async {
  final root = await Directory.systemTemp.createTemp('work-stage-adoption-');
  final file = File('${root.path}/adoption.sqlite');
  AppServices open() => AppServices.scoped(root, AppDatabase(file));
  var services = open();
  var serviceOpen = true;
  final previousCounters = PerformanceCounters.enabled;
  addTearDown(() async {
    PerformanceCounters.enabled = previousCounters;
    if (serviceOpen) await services.close();
    await root.delete(recursive: true);
  });
  final fixture = await BookWorkContinuityFixture.seed(
    services,
    longCatalog: true,
    longCatalogLength: 10000,
  );
  for (
    var number = deepWorkFirstEdit;
    number < _first + _batchSize * _batches;
    number++
  ) {
    await fixture.saveProof(number, _original(number));
  }
  final ready = await fixture
      .variants(1)
      .fillMissingWorkCatalog(fixture.rescued, fixture.token);
  final initial = await appendDeepWorkEdits(
    fixture.variants(1),
    ready,
    fixture.chapters,
    fixture.token,
    first: deepWorkFirstEdit,
    last: _first - 1,
  );
  BookChapterVariants variants() =>
      BookChapterVariants(services.books, fixture.book, fixture.at(1));
  var branch = initial;
  PerformanceCounters.enabled = true;
  int count(String key) => PerformanceCounters.snapshot()[key] ?? 0;
  final initialNetwork = count('network.started');
  for (var batch = 0; batch < _batches; batch++) {
    final first = _first + batch * _batchSize;
    final reads = count('db.queries');
    final timer = Stopwatch()..start();
    branch = await appendDeepWorkEdits(
      variants(),
      branch,
      fixture.chapters,
      fixture.token,
      first: first,
      last: first + _batchSize - 1,
    );
    timer.stop();
    final queries = count('db.queries') - reads;
    expect(
      queries,
      lessThan(300),
      reason: 'read shared history once per stage',
    );
    expect(branch.id, initial.id);
    expect(branch.count, initial.count + (batch + 1) * _batchSize);
    debugPrintSynchronously(
      'ZP_STAGE_ADOPTION_BATCH batch=${batch + 1} first=$first '
      'chapters=$_batchSize versions=${branch.count} '
      'queries=$queries elapsedMs=${timer.elapsedMilliseconds}',
    );
    if (batch == 1) {
      await services.close();
      serviceOpen = false;
      services = open();
      serviceOpen = true;
      final branches = await variants().workBranches(fixture.token);
      expect(branches.singleWhere((row) => row.id == initial.id), branch);
    }
  }
  await _verifyStageVersions(variants(), fixture, initial, branch);
  expect(count('network.started') - initialNetwork, 0);
}

Future<void> _verifyStageVersions(
  BookChapterVariants variants,
  BookWorkContinuityFixture fixture,
  BookWorkBranch initial,
  BookWorkBranch branch,
) async {
  const total = _batchSize * _batches;
  final token = fixture.token;
  final history = await variants.workHistory(branch.id, token);
  final expected = [
    for (var position = 0; position < total; position++) _first + position,
  ];
  expect(
    history.take(total).map((item) => item.chapterId),
    expected.reversed.map((number) => fixture.at(number).id),
  );
  expect(history[total].id, initial.head);
  final edition = await variants.workEdition(branch.id, branch.head!, token);
  expect(edition.catalog, hasLength(10000));
  final numbers = {
    for (final number in expected) fixture.at(number).id: number,
  };
  final restored = <List<Object>>[];
  for (final chapter in edition.changed) {
    final number = numbers[chapter.chapter.id];
    if (number == null) continue;
    final text = await variants.readWorkChapter(chapter, token);
    expect(text.original, _original(number));
    expect(text.modified, deepWorkDraft(number));
    restored.add([number, text.original, text.modified]);
  }
  expect(restored, hasLength(total));
  debugPrintSynchronously(
    'ZP_STAGE_ADOPTION_HISTORY chapters=10000 adopted=$total '
    'versions=${branch.count} network=0 text=${versionTextDigest(jsonEncode(restored))}',
  );
}

String _original(int number) => '第 $number 章记录了旧码头的原作灯号。';

Future<void> _verifyHistoricalAdoption() async {
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  final fixture = await BookWorkStageFixture.seed(app.services);
  final original = fixture.branch;
  final plan = await fixture.plan(BookWorkStageFixture.scope());
  final changes = [
    for (final item in plan.chapters.take(2))
      (
        chapter: item.chapter,
        anchor: item.anchor,
        draft: BookWorkStageFixture.drafts[item.number]!,
        summary: BookWorkStageFixture.summaries[item.number],
        pendingChecks: const ['核对船只交接记录'],
      ),
  ];
  final work = fixture.work;
  final last = work.variants(4);
  final reading = await work.reading(original);
  final text = (await reading.read(last.chapter, work.token)).body;
  const newerText = '只保留在当前版本的远章。';
  final updated = await last.adoptWorkDraft(
    branchId: original.id,
    edition: original.head!,
    anchor: workDraftChapter(
      work.book.id,
      last.chapter.id,
      reading.scope,
      text,
    ).anchor(last.chapter.id, 0, text.length),
    draft: newerText,
    token: work.token,
  );
  final variants = work.variants(1);
  final before = await app.services.db.rows(
    "SELECT key, value FROM app_meta WHERE key GLOB 'books_variants:*' ORDER BY key",
  );
  var arrivedAtCommit = false;
  final cancelled = CancellationToken();
  await expectLater(
    variants.adoptWorkStage(
      expected: updated,
      sourceEdition: original.head,
      chapters: changes,
      forkName: '旧稿另存',
      revalidate: () async {},
      token: cancelled,
      onAdopted: (branch, check) async {
        expect(branch.count, original.count + 2);
        arrivedAtCommit = true;
        cancelled.cancel();
        check();
      },
    ),
    throwsA(isA<RequestCancelled>()),
  );
  expect(arrivedAtCommit, isTrue);
  expect(
    await app.services.db.rows(
      "SELECT key, value FROM app_meta WHERE key GLOB 'books_variants:*' ORDER BY key",
    ),
    before,
  );
  final fork = await variants.adoptWorkStage(
    expected: updated,
    sourceEdition: original.head,
    chapters: changes,
    forkName: '旧稿另存',
    revalidate: () async {},
    token: work.token,
  );
  expect(fork.id, isNot(updated.id));
  expect(fork.fork, (
    branch: original.id,
    revision: original.head!,
    number: original.count,
  ));
  final reopened = await work.reading(fork);
  expect((await reopened.read(last.chapter, work.token)).body, text);
  final current = await work.reading(updated);
  expect((await current.read(last.chapter, work.token)).body, newerText);
  final history = await variants.workHistory(fork.id, work.token);
  for (final (index, item) in changes.indexed) {
    expect((await reopened.read(item.chapter, work.token)).body, item.draft);
    expect(history[1 - index].chapterId, item.chapter.id);
  }
}

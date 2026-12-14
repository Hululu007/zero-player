import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/publications/application/publication_acquisitions.dart';
import 'package:zero_player/features/publications/application/publication_discovery.dart';
import 'package:zero_player/features/publications/data/publication_http.dart';
import 'package:zero_player/features/publications/data/publication_share.dart';
import 'package:zero_player/features/publications/data/publication_space.dart';
import 'package:zero_player/features/publications/data/publication_store.dart';
import 'package:zero_player/features/publications/data/publication_transfer.dart';
import 'package:zero_player/features/publications/domain/acquisition_task.dart';
import 'package:zero_player/features/publications/domain/publication.dart';

import '../../test_support/publication_range_fixture.dart';
import '../../test_support/local_book_fixtures.dart';

const _occupied = 60 << 20;
final _blocker = publicationId('other storage');

void main() {
  for (var limit = 1; limit <= 4; limit++) {
    test(
      'shared queue fills $limit slots and drains five jobs',
      () => _queue(limit),
    );
  }
  test(
    'recovery preserves foreground ownership and close pauses queued jobs',
    () => _queue(2, interrupt: true),
  );
  test(
    'a stopped worker releases its queue and preserves foreground jobs',
    () => _withTransfer((fixture, source) async {
      final store = fixture.store;
      final task = (await store.task(fixture.id))!;
      await store.markQueued(task.id, '1:worker:old', task.generation);
      await store.pauseUnavailableWorker(task);
      expect((await store.task(task.id))!.state, AcquisitionState.paused);
      const front = '1:foreground:current';
      await store.markQueued(task.id, front, task.generation);
      await store.pauseUnavailableWorker(task);
      expect((await store.task(task.id))!.state, AcquisitionState.waiting);
      expect(await store.claim(task.id, '1:worker:new'), isNull);
      final claimed = await store.claim(task.id, front);
      expect(claimed!.owner, front);
      await store.pauseUnavailableWorker(claimed);
      expect((await store.task(task.id))!.owner, front);
      await store.updateTask(claimed, AcquisitionState.paused);
    }),
  );
  test(
    'quota denial parks a new download without writing a part',
    () => _withTransfer(_verifyWaiting),
  );
  test(
    'denied resume keeps its verified range for the next attempt',
    () => _withTransfer(_verifyRangeRetry),
  );
  test(
    'denial before a single-stream restart keeps the old verified range',
    () => _withTransfer(_verifySingleRetry),
  );
  test(
    'unknown length waits for a new reservation before writing the next window',
    () => _withTransfer(_verifyWindow, unknownLength: true),
  );
  test(
    'device headroom can be tighter than the remaining quota',
    () => _withTransfer(
      _verifyDisk,
      freeBytes: PublicationSpace.minFree + (3 << 20),
    ),
  );
}

Future<void> _withTransfer(
  Future<void> Function(_Running, PublicationRangeFixture) verify, {
  bool unknownLength = false,
  int freeBytes = 4 << 30,
}) async {
  final source = await PublicationRangeFixture.start(
    unknownLength: unknownLength,
  );
  addTearDown(source.close);
  final fixture = await _Running.start(source, freeBytes);
  addTearDown(fixture.close);
  await verify(fixture, source);
}

Future<void> _verifyWaiting(
  _Running fixture,
  PublicationRangeFixture source,
) async {
  final bytes = samplePdf();
  final digest = sha256.convert(bytes).toString();
  final file = fixture.space.managedFile(digest, PublicationFormat.pdf);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes);
  await fixture.store.db.write(
    'INSERT INTO publication_files(digest,format,bytes,placement) VALUES(?,?,?,?)',
    [digest, 'pdf', bytes.length, 'managed'],
  );
  final held = _occupied - bytes.length;
  await fixture.space.reserve(_blocker, held, used: held);

  final task = await fixture.run();

  expect(task.state, AcquisitionState.waiting);
  expect(task.problem, PublicationProblem.space);
  expect(task.spaceShortfall, (
    requiredBytes: source.bytes.length,
    availableBytes: 4 << 20,
    protectedBytes: bytes.length,
  ));
  expect(task.received, 0);
  expect(task.failures, isEmpty);
  expect(source.requests, ['bytes=0-0']);
  expect(await fixture.part.exists(), isFalse);
  expect(await file.readAsBytes(), bytes);
  expect((await fixture.space.usage()).reserved, 0);

  final reopened = PublicationStore(
    AppDatabase(File('${fixture.root.path}/waiting.sqlite')),
  );
  addTearDown(reopened.db.close);
  expect(
    (await reopened.task(fixture.id))!.spaceShortfall,
    task.spaceShortfall,
  );
}

Future<void> _verifyRangeRetry(
  _Running fixture,
  PublicationRangeFixture source,
) async {
  await fixture.writeCheckpoint(source);
  await fixture.space.reserve(_blocker, _occupied, used: _occupied);
  final paused = await fixture.run();

  expect(paused.state, AcquisitionState.paused);
  expect(paused.problem, PublicationProblem.space);
  expect(paused.received, PublicationTransfer.sliceBytes);
  expect(paused.failures, isEmpty);
  expect(source.requests, ['bytes=0-0']);
  expect(await fixture.part.length(), PublicationTransfer.sliceBytes);
  expect((await fixture.space.usage()).reserved, 0);

  await fixture.space.release(_blocker);
  source.requests.clear();
  final downloaded = await fixture.run();
  expect(downloaded.state, AcquisitionState.downloaded);
  expect(downloaded.spaceShortfall, isNull);
  expect(
    source.requests,
    unorderedEquals([
      'bytes=0-0',
      'bytes=4194304-8388607',
      'bytes=8388608-9437183',
    ]),
  );
  expect(
    await publicationFileDigest(fixture.part, CancellationToken()),
    sha256.convert(source.bytes).toString(),
  );
}

Future<void> _verifySingleRetry(
  _Running fixture,
  PublicationRangeFixture source,
) async {
  await fixture.writeCheckpoint(source);
  final task = (await fixture.store.task(fixture.id))!;
  await fixture.store.updateTask(
    task,
    AcquisitionState.paused,
    failures: [
      (
        candidate: 0,
        problem: PublicationProblem.rateLimit,
        at: DateTime.now(),
        retryAt: null,
      ),
    ],
  );
  await fixture.space.reserve(_blocker, _occupied, used: _occupied);
  final paused = await fixture.run();
  expect(paused.state, AcquisitionState.paused);
  expect(paused.received, PublicationTransfer.sliceBytes);
  expect(paused.failures.single.problem, PublicationProblem.rateLimit);
  expect(source.requests, ['all']);
  expect(
    await fixture.part.readAsBytes(),
    source.bytes.sublist(0, PublicationTransfer.sliceBytes),
  );
  expect(
    await fixture.store.db.rows(
      'SELECT start FROM publication_ranges WHERE task=?',
      [fixture.id],
    ),
    [
      {'start': 0},
    ],
  );
}

Future<void> _verifyWindow(_Running fixture, PublicationRangeFixture _) async {
  const occupied = 56 << 20;
  await fixture.space.reserve(_blocker, occupied, used: occupied);
  final task = await fixture.run();
  expect(task.state, AcquisitionState.paused);
  expect(task.problem, PublicationProblem.space);
  expect(task.spaceShortfall, (
    requiredBytes: 16 << 20,
    availableBytes: 8 << 20,
    protectedBytes: 0,
  ));
  expect(task.received, greaterThan(0));
  expect(task.received, lessThanOrEqualTo(8 << 20));
  expect(task.received, await fixture.part.length());
  expect((await fixture.space.usage()).used, occupied + task.received);
  expect((await fixture.space.usage()).reserved, 0);
}

Future<void> _verifyDisk(
  _Running fixture,
  PublicationRangeFixture source,
) async {
  final task = await fixture.run();
  expect(task.state, AcquisitionState.waiting);
  expect(task.spaceShortfall, (
    requiredBytes: source.bytes.length,
    availableBytes: 3 << 20,
    protectedBytes: 0,
  ));
  expect(await fixture.part.exists(), isFalse);
}

final class _Running {
  _Running(
    this.id,
    this.root,
    this.network,
    this.discovery,
    this.transfer,
    this.runner,
  );

  final String id;
  final Directory root;
  final MediaHttpClient network;
  final PublicationDiscovery discovery;
  final PublicationTransfer transfer;
  final PublicationAcquisitions runner;

  PublicationSpace get space => transfer.space;
  PublicationStore get store => space.store;
  File get part => transfer.part(id);

  static Future<_Running> start(
    PublicationRangeFixture source,
    int freeBytes,
  ) async {
    final root = await Directory.systemTemp.createTemp(
      'publication-space-wait-',
    );
    final store = PublicationStore(
      AppDatabase(File('${root.path}/waiting.sqlite')),
    );
    final network = MediaHttpClient(allowPrivateNetworks: true);
    final http = PublicationHttp(
      network,
      authorize: (_) {},
      allowLoopback: true,
    );
    final space = PublicationSpace(
      store,
      Directory('${root.path}/publications'),
      freeBytes: (_) async => freeBytes,
    );
    await space.setLimit(64 << 20);
    final transfer = PublicationTransfer(http, space);
    final discovery = PublicationDiscovery(store, http, (_) => true);
    final runner = PublicationAcquisitions(
      store,
      discovery,
      PublicationShareResolver(http),
      transfer,
      (_) {},
    );
    final id = await store.addTask(
      const PublicationEdition(
        id: 'space-wait-fixture',
        title: 'Local reference',
      ),
      [source.candidate],
    );
    return _Running(id, root, network, discovery, transfer, runner);
  }

  Future<AcquisitionTask> run() async {
    runner.start(id);
    final watch = Stopwatch()..start();
    while (runner.busy && watch.elapsed < const Duration(seconds: 15)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(runner.busy, isFalse);
    return (await store.task(id))!;
  }

  Future<void> writeCheckpoint(PublicationRangeFixture source) async {
    const count = PublicationTransfer.sliceBytes;
    final saved = source.bytes.sublist(0, count);
    final uri = source.uri;
    final identity = publicationId(
      '${source.candidate.id}\n${uri.origin}${uri.path}\n"release-v1"\n${source.bytes.length}',
    );
    await part.parent.create(recursive: true);
    await part.writeAsBytes(saved, flush: true);
    await store.db.write('INSERT INTO publication_transfer VALUES(?,?)', [
      id,
      identity,
    ]);
    await store.db.write('INSERT INTO publication_ranges VALUES(?,?,?)', [
      id,
      0,
      sha256.convert(saved).toString(),
    ]);
    await space.release(id, used: count);
    await store.updateTask(
      (await store.task(id))!,
      AcquisitionState.paused,
      received: count,
      total: source.bytes.length,
    );
  }

  Future<void> close() async {
    await runner.close();
    discovery.close();
    network.close();
    await store.db.close();
    await root.delete(recursive: true);
  }
}

Future<void> _queue(int limit, {bool interrupt = false}) async {
  final source = await PublicationRangeFixture.start();
  addTearDown(source.close);
  final fixture = await _Running.start(source, 4 << 30);
  addTearDown(fixture.close);
  final store = fixture.store;
  final other = PublicationStore(
    AppDatabase(File('${fixture.root.path}/waiting.sqlite')),
  );
  addTearDown(other.db.close);
  final http = PublicationHttp(
    fixture.network,
    authorize: (_) {},
    allowLoopback: true,
  );
  final gate = Completer<void>();
  PublicationAcquisitions runner(PublicationStore db, bool background) {
    final discovery = PublicationDiscovery(
      db,
      http,
      (_) => true,
      limitProvider: (_) => limit,
    );
    addTearDown(discovery.close);
    final worker = PublicationAcquisitions(
      db,
      discovery,
      PublicationShareResolver(http),
      PublicationTransfer(
        http,
        PublicationSpace(
          db,
          fixture.space.directory,
          freeBytes: (_) async => 4 << 30,
        ),
      ),
      (_) {},
      background: background,
      checkDownload: () => gate.future,
    );
    addTearDown(worker.close);
    return worker;
  }

  final front = runner(store, false);
  final back = runner(other, true);
  addTearDown(() {
    if (!gate.isCompleted) gate.complete();
  });
  final ids = [
    fixture.id,
    for (var i = 1; i < 5; i++)
      await store.addTask(PublicationEdition(id: 'job-$i', title: 'title $i'), [
        source.candidate,
      ]),
  ];
  for (final id in ids.take(interrupt ? 5 : limit)) {
    front.start(id);
  }
  await _waitForQueue(
    () async =>
        (await store.tasks()).where((t) => t.owner != null).length == limit,
  );
  final first = (await store.task(ids.first))!;
  await back.recover(oldHostOnly: false);
  expect((await other.task(first.id))!.owner, first.owner);
  expect(await other.claim(first.id, 'other'), isNull);
  if (interrupt) {
    final closing = front.close();
    gate.complete();
    await closing;
    await back.recover();
    expect(
      (await other.tasks()).map((t) => t.state),
      everyElement(AcquisitionState.paused),
    );
    back.start(ids.last);
    await _waitForQueue(() async => !back.busy);
    expect((await other.task(ids.last))!.state, AcquisitionState.downloaded);
    return;
  }
  for (final id in ids.skip(limit)) {
    back.start(id);
  }
  await Future<void>.delayed(const Duration(milliseconds: 250));
  expect((await store.tasks()).where((t) => t.owner != null), hasLength(limit));
  gate.complete();
  await _waitForQueue(() async => !front.busy && !back.busy);
  final tasks = await store.tasks();
  expect(
    tasks.map((t) => t.state),
    everyElement(AcquisitionState.downloaded),
    reason: tasks.map((t) => t.problem).join(','),
  );
  expect(tasks.map((t) => t.generation), everyElement(1));
}

Future<void> _waitForQueue(Future<bool> Function() check) => (() async {
  while (!await check()) {
    await Future<void>.delayed(const Duration(milliseconds: 15));
  }
})().timeout(const Duration(seconds: 20));

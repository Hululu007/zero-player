import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/publications/application/publication_module.dart';
import 'package:zero_player/features/publications/data/publication_transfer.dart';
import 'package:zero_player/features/publications/domain/acquisition_task.dart';
import 'package:zero_player/features/publications/domain/publication.dart';

import '../../test_support/local_book_fixtures.dart';

void main() {
  late AppServices services;
  setUp(() async {
    final root = await Directory.systemTemp.createTemp(
      'publication-lifecycle-',
    );
    services = AppServices.scoped(
      root,
      AppDatabase.memory(),
      allowPrivateNetworks: true,
    );
    addTearDown(() async {
      await services.close();
      await root.delete(recursive: true);
    });
    await services.supervision.load();
    await services.settings.load();
    await services.settings.update({'publicationAutomaticImport': false});
  });

  test(
    'disabling publication drains active and queued work and keeps verified ranges',
    () => _verifyDownloadSuspension(services),
  );
  test(
    'publication disable revokes old reader access without blocking cloud scope',
    () => _verifyReaderAndCloud(services),
  );
}

Future<void> _verifyReaderAndCloud(AppServices services) async {
  final module = services.publications;
  final original = File('${services.root.path}/local.mobi');
  await original.writeAsBytes(sampleKindle());
  await module.workflow.importLocal(original);
  final holding = (await module.library.holdings()).single;
  final reading = await module.library.open(holding, CancellationToken());
  try {
    expect(reading.allowed(), isTrue);
    await _setEnabled(services, false);
    final url = Uri.https('pan.quark.cn', '/s/fixture');
    expect(() => module.shares.http.authorize(url), throwsA(_moduleDisabled));
    expect(() => module.cloudShares.http.authorize(url), returnsNormally);
    expect(() => module.requireCloudAccess('公开测试文件'), returnsNormally);
    await expectLater(module.library.holdings(), throwsA(_moduleDisabled));
    await expectLater(
      module.library.open(holding, CancellationToken()),
      throwsA(_moduleDisabled),
    );
    expect(reading.allowed(), isFalse);

    await _setEnabled(services, true);
    expect(reading.allowed(), isFalse);
    final reopened = await module.library.open(holding, CancellationToken());
    try {
      expect(reopened.allowed(), isTrue);
    } finally {
      await module.space.unlease(reopened.lease);
    }
  } finally {
    await module.space.unlease(reading.lease);
  }
}

Future<void> _verifyDownloadSuspension(AppServices services) async {
  final fixture = await _RangeServer.start();
  addTearDown(fixture.close);
  final module = services.publications;
  await module.workflow.initialize();
  final primary = await fixture.enqueue(module, 'main');
  final held = await fixture.enqueue(module, 'held');
  final queued = await fixture.enqueue(module, 'queued');

  final active = await _awaitTask(
    module,
    primary,
    (task) => task.received == PublicationTransfer.sliceBytes,
  );
  expect((await module.store.task(queued))!.state, AcquisitionState.waiting);
  await _setEnabled(services, false);
  final paused = (await module.store.task(primary))!;
  expect(paused.state, AcquisitionState.paused);
  expect(paused.received, active.received);
  expect(paused.generation, active.generation);
  expect(paused.problem, isNull);
  expect((await module.store.task(held))!.state, AcquisitionState.paused);
  expect((await module.store.task(queued))!.state, AcquisitionState.paused);
  expect(
    await module.store.db.rows(
      'SELECT start FROM publication_ranges WHERE task=?',
      [primary],
    ),
    [
      {'start': 0},
    ],
  );
  await expectLater(module.workflow.start(primary), throwsA(_moduleDisabled));
  expect(
    fixture.requests.any((request) => request.startsWith('/queued')),
    isFalse,
  );

  await _setEnabled(services, true);
  expect((await module.store.task(primary))!.state, AcquisitionState.paused);
  fixture.finishHeldResponses();
  fixture.requests.clear();
  await module.workflow.start(primary);
  final complete = await _awaitTask(
    module,
    primary,
    (task) => task.state == AcquisitionState.downloaded,
  );
  expect(complete.received, fixture.bytes.length);
  expect(
    fixture.requests,
    unorderedEquals([
      '/main.pdf bytes=0-0',
      '/main.pdf bytes=${PublicationTransfer.sliceBytes}-${fixture.bytes.length - 1}',
    ]),
  );
  expect(
    await publicationFileDigest(
      module.workflow.transfer.part(primary),
      CancellationToken(),
    ),
    sha256.convert(fixture.bytes).toString(),
  );
}

final _moduleDisabled = isA<PublicationFailure>().having(
  (error) => error.problem,
  'problem',
  PublicationProblem.moduleDisabled,
);

Future<void> _setEnabled(AppServices services, bool enabled) async {
  await services.settings.update({'publicationsEnabled': enabled});
  await services.syncPublicationModule();
}

Future<AcquisitionTask> _awaitTask(
  PublicationModule module,
  String id,
  bool Function(AcquisitionTask) ready,
) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 10)) {
    final task = (await module.store.task(id))!;
    if (ready(task)) return task;
    if (task.problem != null) fail('Unexpected task problem ${task.problem}');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  throw StateError('Publication task did not reach the expected state');
}

final class _RangeServer {
  _RangeServer(this.server);

  final HttpServer server;
  final bytes = Uint8List(PublicationTransfer.sliceBytes + 8192)
    ..setAll(0, samplePdf());
  final requests = <String>[];
  final _release = Completer<void>();

  static Future<_RangeServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fixture = _RangeServer(server);
    server.listen((request) {
      unawaited(fixture._serve(request).catchError((Object _) {}));
    });
    return fixture;
  }

  Future<String> enqueue(PublicationModule module, String name) async {
    final candidate = AcquisitionCandidate(
      source: 'manual',
      link: Uri.parse('http://127.0.0.1:${server.port}/$name.pdf'),
      format: PublicationFormat.pdf,
    );
    final id = await module.store.addTask(
      PublicationEdition(id: 'fixture-$name', title: 'Local reference $name'),
      [candidate],
    );
    await module.workflow.start(id);
    return id;
  }

  Future<void> _serve(HttpRequest request) async {
    final range = request.headers.value(HttpHeaders.rangeHeader);
    requests.add('${request.uri.path} $range');
    final response = request.response;
    final match = RegExp(r'^bytes=(\d+)-(\d+)$').firstMatch(range ?? '');
    final start = match == null ? 0 : int.parse(match[1]!);
    final end = match == null ? bytes.length - 1 : int.parse(match[2]!);
    if (request.uri.path != '/main.pdf' || start != 0) await _release.future;
    response.headers
      ..contentType = ContentType('application', 'pdf')
      ..set(HttpHeaders.etagHeader, '"module-fixture"');
    if (match != null) {
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/${bytes.length}',
      );
    }
    response.contentLength = end - start + 1;
    response.add(bytes.sublist(start, end + 1));
    await response.close();
  }

  void finishHeldResponses() {
    if (!_release.isCompleted) _release.complete();
  }

  Future<void> close() async {
    finishHeldResponses();
    await server.close(force: true);
  }
}

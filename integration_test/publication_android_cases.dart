part of 'publications_native_test.dart';

void _androidTests() {
  _androidWorkerLifecycleTests();
  testWidgets(
    'capacity denial waits without writing, then downloads exact ranges',
    (tester) => _withServices(
      (services) => verifyPublicationCapacityFlow(tester, services),
      allowPrivate: true,
    ),
  );
  testWidgets(
    'Android opens independent AES and ZipCrypto fixtures',
    (_) => _encryptedArchives(CancellationToken(), _zipEvidence),
    skip: !Platform.isAndroid || _zipEvidence.isEmpty,
  );
}

void _androidWorkerLifecycleTests() {
  testWidgets(
    'Android returns a retryable failure on worker startup timeout and keeps the foreground owner',
    (_) => _withServices(_workerStartupTimeout, allowPrivate: true),
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 2)),
  );
  testWidgets(
    'Android dataSync host checkpoints, pauses and resumes a real PDF',
    (_) => _withServices(
      (services) => _androidDownload(services, timeout: false),
      allowPrivate: true,
    ),
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'Android dataSync stops when the publication module is disabled',
    (_) => _withServices(
      (services) =>
          _androidDownload(services, timeout: false, disableModule: true),
      allowPrivate: true,
    ),
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'Android dataSync checkpoints on system timeout and resumes in foreground',
    (_) => _withServices(
      (services) => _androidDownload(services, timeout: true),
      allowPrivate: true,
    ),
    skip: !Platform.isAndroid || !_timeoutProbe,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

Future<void> _androidDocumentBudget(AppServices services) async {
  final module = services.publications;
  const channel = MethodChannel('zero_player/publications_files');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  int? declared = (512 << 20) + 1;
  var remaining = 9 << 20;
  var reads = 0;
  var releases = 0;
  messenger.setMockMethodCallHandler(channel, (call) async {
    switch (call.method) {
      case 'choose':
        return {'name': 'Publisher scan.pdf', 'size': declared};
      case 'read':
        reads++;
        final count = remaining.clamp(0, 512 << 10);
        remaining -= count;
        return Uint8List(count);
      case 'release':
        releases++;
        return null;
    }
    throw MissingPluginException(call.method);
  });
  try {
    await expectLater(
      module.workflow.withAndroidDocument(
        (_) async => fail('oversize selection'),
      ),
      throwsA(
        isA<PublicationFailure>().having(
          (failure) => failure.problem,
          'problem',
          PublicationProblem.invalid,
        ),
      ),
    );
    expect(reads, 0);
    expect(releases, 1);
    declared = null;
    await module.workflow.withAndroidDocument((selected) async {
      expect(await selected.file.length(), 9 << 20);
      final usage = await module.space.usage();
      expect(usage.used, 9 << 20);
      expect(usage.reserved, 0);
      expect(releases, 2);
    });
    expect(reads, 19);
    final usage = await module.space.usage();
    expect(usage.used, 0);
    expect(usage.reserved, 0);
  } finally {
    messenger.setMockMethodCallHandler(channel, null);
  }
}

Future<void> _androidDownload(
  AppServices services, {
  required bool timeout,
  bool disableModule = false,
}) async {
  await services.settings.update({'allowMetered': true});
  final module = services.publications;
  final bytes = samplePdf();
  final fixture = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  var connections = 0;
  fixture.listen((request) async {
    final first = connections++ == 0;
    await _sendTestPdf(
      request,
      bytes,
      slow: (timeout || disableModule) && first,
    );
  });
  try {
    final link = Uri.parse('http://127.0.0.1:${fixture.port}/fixture.pdf');
    final edition = PublicationEdition(
      id: publicationId('fixture'),
      title: 'Background fixture',
      candidates: [
        AcquisitionCandidate(
          source: 'manual',
          link: link,
          format: PublicationFormat.pdf,
        ),
      ],
    );
    final id = await module.workflow.add(edition, PublicationFormat.pdf);
    final active = await _taskWhen(
      services,
      id,
      (task) => task.state == AcquisitionState.downloading && task.received > 0,
    );
    if (timeout) {
      debugPrint('Publication Android timeout transfer running under dataSync');
      await _recoverAfterTimeout(services, id);
    } else if (disableModule) {
      await _pauseForModule(services, active, () => connections);
    } else {
      await module.workflow.pause(active);
      final paused = await _taskWhen(
        services,
        id,
        (task) => task.state == AcquisitionState.paused,
      );
      expect(paused.received, greaterThan(0));
      await module.workflow.start(id);
    }
    final complete = await _taskWhen(
      services,
      id,
      (task) => task.state == AcquisitionState.downloaded,
    );
    expect(
      complete.state,
      AcquisitionState.downloaded,
      reason: complete.problem?.name,
    );
    expect(await module.workflow.transfer.part(id).readAsBytes(), bytes);
    await module.workflow.finish(complete);
    expect((await module.library.holdings()).single.resident, isTrue);
    debugPrint('Publication Android PDF imported after dataSync transfer');
  } finally {
    await fixture.close(force: true);
  }
}

Future<void> _pauseForModule(
  AppServices services,
  AcquisitionTask active,
  int Function() requests,
) async {
  final module = services.publications;
  await services.settings.update({'publicationsEnabled': false});
  await services.syncPublicationModule();
  final paused = await _taskWhen(
    services,
    active.id,
    (task) => task.state == AcquisitionState.paused,
  );
  expect(paused.received, greaterThan(0));
  expect(paused.generation, active.generation);
  final before = requests();
  await expectLater(
    module.workflow.start(active.id),
    throwsA(
      isA<PublicationFailure>().having(
        (error) => error.problem,
        'problem',
        PublicationProblem.moduleDisabled,
      ),
    ),
  );
  await Future<void>.delayed(const Duration(milliseconds: 800));
  expect(requests(), before);
  await services.settings.update({'publicationsEnabled': true});
  await services.syncPublicationModule();
  await module.workflow.start(active.id);
}

Future<void> _sendTestPdf(
  HttpRequest request,
  List<int> bytes, {
  required bool slow,
}) async {
  final response = request.response;
  response.bufferOutput = false;
  response.headers.contentType = ContentType('application', 'pdf');
  response.contentLength = bytes.length;
  final chunk = slow ? 8 : 64;
  try {
    for (var index = 0; index < bytes.length; index += chunk) {
      response.add(
        bytes.sublist(index, (index + chunk).clamp(0, bytes.length)),
      );
      await response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 450));
    }
    await response.close();
  } on IOException {
    // A pause cancels the stream.
  }
}

Future<void> _recoverAfterTimeout(AppServices services, String id) async {
  final module = services.publications;
  final paused = await _taskWhen(
    services,
    id,
    (task) =>
        task.state == AcquisitionState.paused &&
        task.problem == PublicationProblem.systemWait,
  );
  expect(paused.received, greaterThan(0));
  debugPrint('Publication Android dataSync budget exhausted');
  await Future<void>.delayed(const Duration(milliseconds: 1500));
  await expectLater(
    module.workflow.start(id),
    throwsA(
      isA<PublicationFailure>().having(
        (error) => error.problem,
        'problem',
        PublicationProblem.systemWait,
      ),
    ),
  );
  debugPrint(
    'Publication Android denied restart before returning to foreground',
  );
  final binding = WidgetsBinding.instance;
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (binding.lifecycleState != AppLifecycleState.resumed &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
  expect(binding.lifecycleState, AppLifecycleState.resumed);
  await module.workflow.start(id);
  await _taskWhen(
    services,
    id,
    (task) =>
        task.state == AcquisitionState.resolving ||
        task.state == AcquisitionState.downloading ||
        task.state == AcquisitionState.downloaded,
    afterGeneration: paused.generation,
  );
}

Future<AcquisitionTask> _taskWhen(
  AppServices services,
  String id,
  bool Function(AcquisitionTask) accepts, {
  int? afterGeneration,
  Duration timeout = const Duration(seconds: 35),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    final task = await services.publications.store.task(id);
    if (task != null &&
        (afterGeneration == null || task.generation > afterGeneration)) {
      if (accepts(task)) return task;
      if (task.state == AcquisitionState.failed) {
        throw StateError('Android fixture task failed: ${task.problem?.name}');
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 120));
  }
  final latest = await services.publications.store.task(id);
  throw StateError(
    'Android fixture did not reach the expected state: ${latest?.state.name}',
  );
}

Future<void> _workerStartupTimeout(AppServices services) async {
  await services.settings.update({'allowMetered': true});
  final module = services.publications;
  await module.workflow.initialize();
  final marker = await File('${services.root.path}/delay-worker').create();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final pdf = samplePdf();
  final release = Completer<void>();
  server.listen((request) async {
    if (request.uri.path == '/front.pdf') await release.future;
    request.response.headers.contentType = ContentType('application', 'pdf');
    request.response.contentLength = pdf.length;
    request.response.add(pdf);
    await request.response.close();
  });
  Future<String> add(String name) => module.store.addTask(
    PublicationEdition(id: publicationId(name), title: 'Fixture $name'),
    [
      AcquisitionCandidate(
        source: 'manual',
        link: Uri.http('127.0.0.1:${server.port}', '/$name.pdf'),
        format: PublicationFormat.pdf,
      ),
    ],
  );
  try {
    final id = await add('back');
    await expectLater(
      module.workflow.start(id),
      throwsA(
        isA<PublicationFailure>().having(
          (e) => e.problem,
          'problem',
          PublicationProblem.systemWait,
        ),
      ),
    );
    final failed = (await module.store.task(id))!;
    expect(failed.state, AcquisitionState.failed);
    expect(failed.owner, isNull);
    await marker.delete();
    final front = await add('front');
    await module.workflow.runner.start(front);
    final held = await _taskWhen(services, front, (t) => t.owner != null);
    await module.workflow.start(id);
    expect((await module.store.task(id))!.problem, isNull);
    await _taskWhen(
      services,
      id,
      (t) => t.state == AcquisitionState.downloaded,
    );
    final running = (await module.store.task(front))!;
    expect(running.owner, held.owner);
    expect(running.generation, held.generation);
    release.complete();
    await _taskWhen(
      services,
      front,
      (t) => t.state == AcquisitionState.downloaded,
    );
    expect(await module.workflow.transfer.part(id).readAsBytes(), pdf);
  } finally {
    if (!release.isCompleted) release.complete();
    await server.close(force: true);
  }
}

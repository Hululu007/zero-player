import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/publications/application/publication_android_worker.dart';
import 'package:zero_player/features/publications/data/publication_store.dart';
import 'package:zero_player/features/publications/domain/acquisition_task.dart';
import 'package:zero_player/features/publications/domain/publication.dart';

import '../../test_support/local_book_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the headless worker checks module enablement and task generation', () {
    return HttpOverrides.runWithHttpOverrides(
      _verifyModuleGate,
      _RealHttpOverrides(),
    );
  });
}

Future<void> _verifyModuleGate() async {
  final root = await Directory.systemTemp.createTemp('publication-worker-');
  addTearDown(() => root.delete(recursive: true));
  final db = AppDatabase(File(p.join(root.path, 'zero-player.sqlite')));
  addTearDown(db.close);
  final store = PublicationStore(db);
  final pdf = samplePdf();
  final loopback = await _servePdf(pdf);
  final requests = loopback.requests;

  Future<String> queue(String name) => store.addTask(
    PublicationEdition(id: publicationId(name), title: 'Worker fixture'),
    [
      AcquisitionCandidate(
        source: 'manual',
        link: Uri.http('127.0.0.1:${loopback.port}', '/$name.pdf'),
        format: PublicationFormat.pdf,
      ),
    ],
  );

  Future<AcquisitionTask> task(String id) async => (await store.task(id))!;

  Future<void> enable(bool enabled) => db.write(
    'INSERT OR REPLACE INTO settings(key,value) VALUES (?,?)',
    ['publicationsEnabled', '$enabled'],
  );

  final id = await queue('complete');
  final first = await task(id);
  await enable(false);
  final send = await _launchWorker(root.path);

  Future<void> start(AcquisitionTask job) async {
    await send('start', {'id': job.id, 'generation': job.generation});
  }

  await start(first);
  final paused = await task(id);
  expect(paused.state, AcquisitionState.paused);
  expect(paused.generation, first.generation);
  expect(paused.problem, isNull);
  expect(await send('idle'), isTrue);
  expect(requests, isEmpty);

  await enable(true);
  final replacement = (await store.claim(id, 'fixture-owner'))!;
  await store.updateTask(replacement, AcquisitionState.paused);
  await start(first);
  expect(await send('idle'), isTrue);
  expect((await task(id)).generation, replacement.generation);
  expect((await task(id)).state, AcquisitionState.paused);
  expect(requests, isEmpty);

  await start(replacement);
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (await send('idle') != true && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  final complete = await task(id);
  expect(
    complete.state,
    AcquisitionState.downloaded,
    reason: '${complete.problem}',
  );
  expect(complete.generation, replacement.generation + 1);
  expect(requests, everyElement('/complete.pdf'));
  expect(requests, isNotEmpty);
  final result = File(
    p.join(root.path, 'publications', 'tasks', id, 'download.part'),
  );
  expect(await result.readAsBytes(), pdf);

  final interruptId = await queue('interrupt');
  final interrupt = await task(interruptId);
  await start(interrupt);
  await loopback.heldRequest.timeout(const Duration(seconds: 5));
  // A native pause edge still applies if the persisted value is already true.
  await send('pauseModule').timeout(const Duration(seconds: 5));
  final stopped = await task(interruptId);
  expect(stopped.state, AcquisitionState.paused);
  expect(stopped.generation, interrupt.generation + 1);
  expect(stopped.problem, isNull);
}

Future<({int port, List<String> requests, Future<void> heldRequest})> _servePdf(
  List<int> pdf,
) async {
  final requests = <String>[];
  final heldRequest = Completer<void>();
  final releaseRequest = Completer<void>();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() async {
    releaseRequest.complete();
    await server.close(force: true);
  });
  server.listen((request) async {
    requests.add(request.uri.path);
    if (request.uri.path == '/interrupt.pdf') {
      if (!heldRequest.isCompleted) heldRequest.complete();
      await releaseRequest.future;
      return;
    }
    request.response
      ..headers.contentType = ContentType('application', 'pdf')
      ..contentLength = pdf.length;
    if (request.method != 'HEAD') request.response.add(pdf);
    await request.response.close();
  });
  return (
    port: server.port,
    requests: requests,
    heldRequest: heldRequest.future,
  );
}

Future<Future<Object?> Function(String, [Object?])> _launchWorker(
  String rootPath,
) async {
  const channel = MethodChannel('zero_player/publications_engine');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Future<Object?> send(String method, [Object? args]) async {
    final response = await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, args)),
      null,
    );
    return channel.codec.decodeEnvelope(response!);
  }

  var ready = false;
  messenger.setMockMethodCallHandler(channel, (call) async {
    switch (call.method) {
      case 'root':
        return rootPath;
      case 'ready':
        ready = true;
        return null;
      case 'isMetered':
        return false;
      case 'progress':
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  });
  addTearDown(() async {
    try {
      if (ready) await send('stop');
    } finally {
      channel.setMethodCallHandler(null);
      messenger.setMockMethodCallHandler(channel, null);
    }
  });
  await runPublicationAndroidWorker(allowLoopback: true);
  expect(ready, isTrue);
  return send;
}

final class _RealHttpOverrides extends HttpOverrides {}

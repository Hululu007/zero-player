import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/network/request_scheduler.dart';
import '../../test_support/http_test_server.dart';

void main() {
  test('retry transient GET once and respect long Retry-After', () async {
    var calls = 0;
    final server = await HttpTestServer.start((request) async {
      calls++;
      if (request.uri.path == '/limited') {
        request.response.statusCode = 429;
        request.response.headers.set('retry-after', '60');
      } else if (calls == 1) {
        request.response.statusCode = 503;
        request.response.headers.set('retry-after', '0');
      } else {
        request.response.write('ok');
      }
    });
    final http = MediaHttpClient(allowPrivateNetworks: true);
    try {
      final client = DocumentClient(http);
      expect((await client.get(server.baseUri)).text, 'ok');
      expect(calls, 2);
      await expectLater(
        client.get(server.baseUri.resolve('limited')),
        throwsA(isA<RemoteFailure>()),
      );
      expect(calls, 3);
    } finally {
      http.close();
      await server.close();
    }
  });
  test(
    'attachment idle allowance and byte counts are scoped to one request',
    () async {
      final stalled = Completer<void>();
      final server = await HttpTestServer.start((request) async {
        // Never reuse a partially delivered connection for the next case.
        request.response.persistentConnection = false;
        request.response.bufferOutput = false;
        request.response.write('abc');
        await request.response.flush();
        if (request.uri.path == '/stall') {
          await stalled.future;
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 800));
        request.response.write('defg');
      });
      final http = MediaHttpClient(
        allowPrivateNetworks: true,
        timeout: const Duration(milliseconds: 500),
      );
      try {
        final client = DocumentClient(http);
        final bytes = <int>[];
        final data = await client.get(
          server.baseUri,
          bodyIdleTimeout: const Duration(seconds: 4),
          onBytes: bytes.add,
        );
        expect(data.text, 'abcdefg');
        expect(bytes, [3, 7]);
        final received = <int>[];
        await expectLater(
          withoutDocumentRetries(
            () => client.get(
              server.baseUri.resolve('stall'),
              onBytes: received.add,
            ),
          ),
          throwsA(
            isA<RemoteFailure>().having(
              (e) => e.kind,
              'kind',
              FailureKind.timeout,
            ),
          ),
        );
        expect(received, [3]);
        final cancel = CancellationToken();
        await expectLater(
          client.get(
            server.baseUri.resolve('stall'),
            cancellation: cancel,
            bodyIdleTimeout: const Duration(seconds: 4),
            onBytes: (n) {
              received.add(n);
              cancel.cancel();
            },
          ),
          throwsA(
            isA<RemoteFailure>().having(
              (e) => e.kind,
              'kind',
              FailureKind.cancelled,
            ),
          ),
        );
        expect(received, [3, 3]);
      } finally {
        stalled.complete();
        http.close();
        await server.close();
      }
    },
  );
  test('cancelling during backoff stops retries', () async {
    final backoff = Completer<Timer>();
    const retryDelay = Duration(seconds: 2);
    var calls = 0;
    final server = await HttpTestServer.start((request) async {
      calls++;
      request.response.statusCode = 503;
      request.response.headers.set(
        'retry-after',
        retryDelay.inSeconds.toString(),
      );
    });
    final http = MediaHttpClient(allowPrivateNetworks: true);
    final token = CancellationToken();
    try {
      final pending = runZoned(
        () => DocumentClient(http).get(server.baseUri, cancellation: token),
        zoneSpecification: ZoneSpecification(
          createTimer: (_, parent, zone, duration, callback) {
            final timer = parent.createTimer(zone, duration, callback);
            if (duration == retryDelay && !backoff.isCompleted) {
              backoff.complete(timer);
            }
            return timer;
          },
        ),
      );
      final checked = expectLater(
        pending,
        throwsA(
          isA<RemoteFailure>().having(
            (e) => e.kind,
            'kind',
            FailureKind.cancelled,
          ),
        ),
      );
      final retryTimer = await backoff.future.timeout(
        const Duration(seconds: 5),
      );
      token.cancel();
      expect(retryTimer.isActive, isFalse);
      await checked;
      expect(calls, 1);
    } finally {
      http.close();
      await server.close();
    }
  });
  test('playback reserve remains available under interactive load', () async {
    final scheduler = RequestScheduler(globalLimit: 3, playbackReserve: 1);
    final first = await scheduler.acquire(Uri.parse('https://a.test'));
    final second = await scheduler.acquire(Uri.parse('https://b.test'));
    var granted = false;
    final queued = scheduler.acquire(Uri.parse('https://c.test')).then((p) {
      granted = true;
      return p;
    });
    final playback = await scheduler.acquire(
      Uri.parse('https://d.test'),
      priority: RequestPriority.playback,
    );
    expect(granted, isFalse);
    first.release();
    second.release();
    playback.release();
    (await queued).release();
    scheduler.close();
  });
}

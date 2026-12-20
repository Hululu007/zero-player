import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/features/books/data/book_download_retry.dart';
import 'package:zero_player/features/books/data/book_download_slots.dart';
import 'package:zero_player/features/books/data/book_download_source_health.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/book_request_limits.dart';
import 'package:zero_player/features/books/domain/book.dart';

BookSource _source(String name) => parseBookSourceRecord({
  'bookSourceName': name,
  'bookSourceUrl': 'https://$name.example/',
  'searchUrl': '/books?q={{key}}',
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'ruleContent': {'content': 'p@text'},
});

void main() {
  final source = _source('first');
  final other = _source('other');
  final response = Document(source.endpoint, const [65]);
  test(
    'an unsafe request cannot be replayed after a 503 or following GET failure',
    () async {
      for (final failPost in [true, false]) {
        final limits = BookRequestLimits();
        final token = CancellationToken();
        var posts = 0;
        await expectLater(
          retryBookChapter(token, 3, () async {
            await limits.request(source, token, () async {
              posts++;
              if (failPost) {
                throw const RemoteFailure(FailureKind.http, '', status: 503);
              }
              return response;
            });
            throw const RemoteFailure(FailureKind.timeout, '');
          }),
          throwsA(isA<RemoteFailure>()),
        );
        expect(posts, 1);
      }
    },
  );
  test(
    'one success does not open the pool, peers advance and a 503 halves capacity',
    () async {
      final limits = BookRequestLimits();
      final token = CancellationToken();
      final started = <int>[];
      final gates = List.generate(8, (_) => Completer<Document>());
      Future<void> check(int count) async {
        await Future<void>.delayed(Duration.zero);
        expect(started, hasLength(count));
      }

      await BookRequestLimits.duringDownload(0, (_) => () {}, () async {
        final work = Future.wait([
          for (var i = 0; i < 8; i++)
            limits
                .request(source, token, () async {
                  started.add(i);
                  return gates[i].future;
                }, retryGet: true)
                .catchError((Object error) {
                  expect(error, isA<RemoteFailure>());
                  return response;
                }),
        ]);
        await check(2);
        gates[0].complete(response);
        await check(3);
        gates[1].complete(response);
        await check(5);
        expect(
          await limits.request(other, token, () async => response),
          response,
        );
        gates[2].completeError(
          const RemoteFailure(FailureKind.http, '', status: 503),
        );
        await check(5);
        gates[3].complete(response);
        await check(6);
        gates[4].complete(response);
        await check(7);
        for (final gate in gates.skip(5)) {
          gate.complete(response);
        }
        await work;
      });
    },
  );
  test(
    'learning survives reopening without changing source identity or slowing a peer',
    () async {
      Object? saved;
      BookRequestLimits open() => BookRequestLimits(
        read: (key) async => saved,
        write: (key, values) async {
          saved = values;
        },
      );
      final token = CancellationToken();
      final before = source.toJson();
      final current = open();
      var sent = 0;
      await expectLater(
        current.request(source, token, () async {
          sent++;
          throw const RemoteFailure(
            FailureKind.http,
            'private page contents',
            status: 429,
            retryAfter: Duration(seconds: 135),
          );
        }, retryGet: true),
        throwsA(
          isA<RemoteFailure>().having(
            (f) => f.retryAfter,
            'wait',
            const Duration(seconds: 135),
          ),
        ),
      );
      expect(saved.toString(), isNot(contains('private')));
      expect((saved as Map).keys, [source.id]);
      expect(source.toJson(), before);
      final fresh = open();
      expect((await fresh.learned(BookSource.fromJson(before)))?.spacing, 500);
      Future<Document> send() async {
        sent++;
        return response;
      }

      await expectLater(
        fresh.request(source, token, send),
        throwsA(isA<RemoteFailure>().having((e) => e.status, 'status', 429)),
      );
      expect(sent, 1);
      expect(await fresh.request(other, token, send), same(response));
      expect(sent, 2);
      expect(await fresh.learned(other), isNull);
      final expired = DateTime.now()
          .subtract(const Duration(days: 8))
          .millisecondsSinceEpoch;
      saved = {
        source.id: {'at': expired, 'until': expired + 135000, 'spacing': 500},
      };
      expect(await open().learned(source), isNull);
    },
  );

  test(
    'concurrent refusals share one window, honor the longest delay and back off next time',
    () async {
      final limits = BookRequestLimits();
      final token = CancellationToken();
      final ready = Completer<void>();
      var count = 0;
      Future<void> request(int millis) => expectLater(
        limits.request(source, token, () async {
          if (++count == 2) ready.complete();
          await ready.future;
          throw RemoteFailure(
            FailureKind.http,
            '',
            status: 429,
            retryAfter: Duration(milliseconds: millis),
          );
        }),
        throwsA(isA<RemoteFailure>()),
      );
      await Future.wait([request(700), request(100)]);
      final initial = (await limits.learned(source))!;
      expect(initial.spacing, 500);
      expect(initial.until!.isAfter(DateTime.now()), isTrue);
      final elapsed = Stopwatch()..start();
      await request(100);
      expect(elapsed.elapsedMilliseconds, greaterThanOrEqualTo(640));
      expect((await limits.learned(source))!.spacing, 1000);
      expect(count, 3);
    },
  );

  test(
    'no retry header uses a finite backoff and other sources retain the only slot',
    () async {
      final token = CancellationToken();
      final pool = BookDownloadSlots(() => 1);
      final limits = BookRequestLimits();
      final waiting = Completer<Duration>();
      var sent = 0;
      final done = BookRequestLimits.duringDownload(
        1,
        (delay) {
          waiting.complete(delay);
          return () {};
        },
        () => retryBookChapter(
          token,
          1,
          () => pool.run(token, () async {
            await limits.request(source, token, () async {
              sent++;
              throw const RemoteFailure(FailureKind.http, '', status: 429);
            }, retryGet: true);
          }),
        ),
      );
      final interrupted = expectLater(done, throwsA(isA<RequestCancelled>()));
      final duration = await waiting.future.timeout(const Duration(seconds: 1));
      expect(duration.inMilliseconds, inInclusiveRange(1200, 2000));
      expect(
        await pool
            .run(CancellationToken(), () async => 42)
            .timeout(const Duration(seconds: 1)),
        42,
      );
      token.cancel();
      await interrupted;
      expect(sent, 1);
      expect(
        await pool
            .run(CancellationToken(), () async => 42)
            .timeout(const Duration(seconds: 1)),
        42,
      );
    },
  );

  test('consecutive cooldowns are shared across chapter workers', () async {
    final limits = BookRequestLimits();
    final token = CancellationToken();
    final pool = BookDownloadSlots(() => 1);
    final waiting = Completer<void>();
    var sent = 0;
    Future<void> refused() async {
      await limits.request(source, token, () async {
        sent++;
        throw const RemoteFailure(
          FailureKind.http,
          '',
          status: 429,
          retryAfter: Duration(milliseconds: 130),
        );
      }, retryGet: true);
    }

    await BookRequestLimits.duringDownload(
      1,
      (_) {
        if (!waiting.isCompleted) waiting.complete();
        return () {};
      },
      () async {
        final stopped = throwsA(isA<BookDownloadSourceUnavailable>());
        final first = expectLater(
          retryBookChapter(token, 1, () => pool.run(token, refused)),
          stopped,
        );
        await waiting.future;
        // The first worker needs to reclaim its slot after cooldown.
        // A fresh chapter with an unused budget gets to send first.
        await pool.run(token, () async {
          await Future<void>.delayed(const Duration(milliseconds: 160));
          await expectLater(retryBookChapter(token, 1, refused), stopped);
        });
        await first;
        expect(sent, 2);
      },
    );
  });

  test(
    'terminal throttles do not replay a POST or consume another outer retry',
    () async {
      final token = CancellationToken();
      final limits = BookRequestLimits();
      var sent = 0;
      await expectLater(
        BookRequestLimits.duringDownload(
          3,
          (_) => () {},
          () => retryBookChapter(token, 3, () async {
            await limits.request(source, token, () async {
              sent++;
              throw const RemoteFailure(
                FailureKind.http,
                '',
                status: 429,
                retryAfter: Duration(seconds: 1),
              );
            });
          }),
        ),
        throwsA(isA<BookDownloadSourceUnavailable>()),
      );
      expect(sent, 1);
      await expectLater(
        limits.request(other, token, () async {
          throw const RemoteFailure(FailureKind.http, '', status: 403);
        }),
        throwsA(isA<RemoteFailure>()),
      );
      expect(await limits.learned(other), isNull);
    },
  );
}

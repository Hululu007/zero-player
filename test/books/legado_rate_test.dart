import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/data/book_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_rate.dart';
import 'package:zero_player/features/books/domain/book.dart';

import '../../test_support/publication_catalogue_fixture.dart';

BookSource _source(Object rate, {String host = 'catalogue.fixture.example'}) =>
    parseBookSourceRecord({
      'bookSourceName': '限速测试',
      'bookSourceUrl': 'https://$host',
      'searchUrl': '/search?q={{key}}',
      'concurrentRate': rate,
      'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
      'ruleContent': {'content': 'p@text', 'nextContentUrl': 'a@href'},
    });

void main() {
  testWidgets(
    'script changes preserve used capacity and wake pending requests',
    (tester) async {
      final http = MediaHttpClient();
      addTearDown(http.close);
      final network = DocumentClient(http);
      final source = _source('2/5000');
      final token = CancellationToken();
      await waitForLegadoRate(network, source, token);
      updateLegadoRate(network, source, '10000');
      var done = 0;
      Future<void> start() async {
        await waitForLegadoRate(network, source, token);
        done++;
      }

      final pending = [start(), start()];
      for (final bad in ['0', '-1', '1/0', '99999999999', '2/a']) {
        updateLegadoRate(network, source, bad);
      }
      await tester.pump();
      expect(done, 0);
      updateLegadoRate(network, source, '4/10000');
      await tester.pump();
      expect(done, 1);
      await tester.pump(const Duration(seconds: 5));
      await Future.wait(pending);
      expect(done, 2);
      final off = _source(0);
      updateLegadoRate(network, off, '5000');
      await waitForLegadoRate(network, off, token);
      await waitForLegadoRate(network, off, token);
    },
  );

  test(
    'source rates round-trip and unsupported declarations never delay access',
    () {
      for (final invalid in [
        0,
        '0',
        -5,
        '1/0',
        '0/5',
        '-2/60',
        'ABC',
        '55/66/7',
        2147483648,
      ]) {
        expect(_source(invalid).legado!.concurrentRate, isNull);
      }
      final saved = BookSource.fromJson(_source('30/5000').toJson());
      expect(saved.legado!.concurrentRate, (count: 30, milliseconds: 5000));
      expect(_source(500).legado!.concurrentRate, (
        count: 1,
        milliseconds: 500,
      ));
    },
  );
  testWidgets(
    'fixed windows share capacity by source and remove cancelled entries immediately',
    (tester) async {
      final http = MediaHttpClient();
      addTearDown(http.close);
      final network = DocumentClient(http);
      final source = _source('2/5000');
      final results = <int>[];
      final token = CancellationToken();
      Future<void> start(
        int n, {
        CancellationToken? request,
        BookSource? target,
      }) async {
        await waitForLegadoRate(network, target ?? source, request ?? token);
        results.add(n);
      }

      final stopped = CancellationToken();
      final first = start(1);
      final second = start(2);
      final cancelled = expectLater(
        start(3, request: stopped),
        throwsA(isA<RequestCancelled>()),
      );
      final next = start(4, target: BookSource.fromJson(source.toJson()));
      final last = start(5);
      final other = start(6, target: _source('2/5000', host: 'other.example'));
      await tester.pump();
      expect(results, [1, 2, 6]);
      stopped.cancel();
      await tester.pump();
      await cancelled;
      expect(results, [1, 2, 6]);
      await tester.pump(const Duration(seconds: 5));
      await Future.wait([first, second, next, last, other]);
      expect(results, [1, 2, 6, 4, 5]);
    },
  );
  test(
    'a text download and standalone fetch share the source budget',
    () async {
      await HttpOverrides.runWithHttpOverrides(
        () => withPublicationCatalogue(
          (site) async {
            final http = MediaHttpClient();
            try {
              final network = DocumentClient(http);
              final client = BookClient(network);
              final source = _source('100');
              final token = CancellationToken();
              final chapter = BookChapter(
                '章节',
                source.endpoint.resolve('/chapter'),
              );
              final elapsed = Stopwatch()..start();
              final body = await client.text(source, chapter, token);
              expect(body, contains('续页'));
              await BookClient(
                network,
              ).fetch(source, source.endpoint.resolve('/file'), token);
              expect(elapsed.elapsedMilliseconds, greaterThanOrEqualTo(197));
              expect(site.requests.map((u) => u.path), [
                '/chapter',
                '/next',
                '/file',
              ]);
            } finally {
              http.close();
            }
          },
          respond: (request) async {
            request.response.headers.contentType = ContentType.html;
            request.response.write(
              request.uri.path == '/chapter'
                  ? '<p>开始</p><a href="/next">下一页</a>'
                  : '<p>续页</p>',
            );
            await request.response.close();
          },
        ),
        _FixtureHttp(),
      );
    },
  );
}

final class _FixtureHttp extends HttpOverrides {}

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_ajax_batch.dart';
import 'package:zero_player/features/books/data/legado/legado_script.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';

BookSource _source({bool lookup = true}) => parseBookSourceRecord({
  'bookSourceName': '补充章节',
  'bookSourceUrl': 'https://catalogue.fixture.example/',
  'searchUrl': '/q/{{key}}',
  'ruleSearch': {
    'bookList': 'li',
    'name': 'a@text',
    'bookUrl': 'a@href',
    'lastChapter': lookup
        ? 'a@href<js>java.ajax(result)</js>strong@text'
        : 'i@text',
  },
  'ruleContent': {'content': 'article@text'},
});

void main() {
  final source = _source();
  final job = LegadoJob(source, source.endpoint, LegadoOperation.books);
  test(
    'only declared listing fields can expand under the new approval',
    () async {
      expect(source.legado!.listRequests, {'search'});
      expect(source.needsScriptReview, isTrue);
      expect(bookScriptApprovalKey(source), startsWith('list-details-v1:'));
      final other = _source(lookup: false);
      expect(other.needsScriptReview, isFalse);
      expect(other.legado!.listRequests, isEmpty);
      for (final invalid in [
        LegadoJob(other, other.endpoint, LegadoOperation.books),
        LegadoJob(source, source.endpoint, LegadoOperation.content),
      ]) {
        await expectLater(
          LegadoAjaxBatch().load(
            invalid,
            ['/one'],
            {},
            CancellationToken(),
            listDetails: true,
            approved: (_) => true,
            guard: null,
            fetch: (_, _, _) => throw StateError('unexpected GET'),
          ),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'throttling stops the queue, aliases share one result and already fetched metadata survives',
    () async {
      final sent = <String>[];
      final documents = <String, String>{};
      final batch = LegadoAjaxBatch();
      final release = Completer<void>();
      final allowances = <int>[];
      await batch.load(
        job,
        [
          '/first',
          'https://catalogue.fixture.example/first',
          '/slow',
          '/busy',
          '/unvisited',
          '/only,{"method":"POST"}',
        ],
        documents,
        CancellationToken(),
        listDetails: true,
        approved: (_) => true,
        guard: null,
        fetch: (request, budget, active) async {
          sent.add(request.uri.path);
          allowances.add(budget);
          if (request.uri.path == '/busy') {
            scheduleMicrotask(release.complete);
            throw const RemoteFailure(FailureKind.http, '稍后再试', status: 429);
          }
          await release.future;
          return Document(request.uri, 'ok'.codeUnits);
        },
      );
      expect(sent, ['/first', '/slow', '/busy']);
      expect(
        allowances.reduce((a, b) => a + b),
        lessThanOrEqualTo(3 * 1024 * 1024),
      );
      expect(documents['/first'], 'ok');
      expect(documents['https://catalogue.fixture.example/first'], 'ok');
      expect(documents[const LegadoNeedsDocument('/busy').skipped], '1');
      expect(batch.remaining, 0);
    },
  );

  testWidgets(
    'timeout keeps completed fields while parent cancellation aborts all pending work',
    (tester) async {
      for (final cancel in [true, false]) {
        final token = CancellationToken();
        final documents = <String, String>{};
        final batch = LegadoAjaxBatch();
        final children = <CancellationToken>[];
        final future = batch.load(
          job,
          ['/ready', '/slow', '/wait'],
          documents,
          token,
          listDetails: true,
          approved: (_) => true,
          guard: null,
          fetch: (request, budget, active) async {
            children.add(active);
            if (request.uri.path != '/ready') {
              final done = Completer<void>();
              final unlink = active.listen(done.complete);
              try {
                await done.future;
                active.check();
              } finally {
                unlink();
              }
            }
            return Document(request.uri, 'ok'.codeUnits);
          },
        );
        await tester.pump();
        final check = cancel
            ? expectLater(future, throwsA(isA<RequestCancelled>()))
            : future;
        if (cancel) token.cancel();
        await tester.pump(const Duration(seconds: 7));
        await check;
        expect(children, hasLength(3));
        expect(children.every((t) => t.isCancelled), isTrue);
        if (cancel) {
          expect(documents, isEmpty);
        } else {
          expect(token.isCancelled, isFalse);
          expect(documents['/ready'], 'ok');
          expect(batch.remaining, 0);
        }
      }
    },
  );
}

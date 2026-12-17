import 'dart:async';

import '../../../../core/network/cancellation_token.dart';
import '../../../../core/network/document_client.dart';
import '../book_request_guard.dart';
import 'legado_encoding.dart';
import 'legado_request.dart';
import 'legado_script.dart';
import 'legado_search_session.dart';
import 'legado_worker.dart';

/// One budget for the entire evaluation, including replays after a missing
/// document. The JS side reconstructs order and duplicates from its input.
final class LegadoAjaxBatch {
  final _elapsed = Stopwatch();
  int _remaining = 20;
  int get remaining => _bytes <= 0 ? 0 : _remaining;
  int _bytes = 3 * 1024 * 1024;

  Future<void> load(
    LegadoJob job,
    List<String> addresses,
    Map<String, String> documents,
    CancellationToken token, {
    bool catalogStep = false,
    bool listDetails = false,
    bool Function(LegadoRequest)? allowReadingQuery,
    required bool Function(Uri) approved,
    required BookRequestGuard? guard,
    required Future<Document> Function(LegadoRequest, int, CancellationToken)
    fetch,
  }) async {
    token.check();
    final declared = listDetails
        ? !catalogStep &&
              job.operation == LegadoOperation.books &&
              job.source.legado?.listRequests.isNotEmpty == true
        : catalogStep
        ? job.operation == LegadoOperation.toc &&
              addresses.length == 1 &&
              job.source.legado?.walksCatalog == true
        : job.source.legado?.usesAjaxAll == true;
    if (!declared || addresses.length > _remaining) {
      throw const FormatException('脚本批量请求超过限制或未声明');
    }
    _remaining -= addresses.length;
    // Validate every member before issuing the first request. Do not allow
    // options to upgrade a list fetch to a form submission or a web script.
    final targets = <String, LegadoRequest>{};
    final requests = <String, LegadoRequest>{};
    for (final address in addresses) {
      late final LegadoRequest request;
      try {
        request = LegadoRequest.parse(
          job.source,
          job.uri,
          address,
          key: job.query,
          page: job.page,
        );
        if (request.web != null ||
            (request.json != null || request.form != null) &&
                (!(catalogStep || listDetails) ||
                    allowReadingQuery?.call(request) != true) ||
            listDetails &&
                (request.zip ||
                    request.bodyScript.isNotEmpty ||
                    request.uri.origin != job.source.endpoint.origin ||
                    !request.uri.isScheme('https')) ||
            !approved(request.uri)) {
          throw const FormatException('请确认书源权限，批量请求只允许本站 GET 或已确认的阅读查询');
        }
      } on FormatException {
        if (!listDetails) rethrow;
        documents[LegadoNeedsDocument(address).skipped] = '1';
        continue;
      }
      guard?.call(request.uri, request.targetKey);
      targets[address] = request;
      requests[request.targetKey] = request;
    }

    final replies = <String, Document>{};
    final queue = requests.values.iterator;
    final active = CancellationToken();
    final unlink = token.listen(active.cancel);
    // Optional row data must not hold up the original results indefinitely.
    // Cancel only these workers on timeout. Parent cancellations still win.
    var timedOut = false;
    var throttled = false;
    var reserved = 0;
    if (listDetails && !_elapsed.isRunning) _elapsed.start();
    final timer = listDetails
        ? Timer(const Duration(seconds: 6) - _elapsed.elapsed, () {
            timedOut = true;
            active.cancel();
          })
        : null;

    Future<void> run() async {
      while (!throttled && queue.moveNext()) {
        active.check();
        final request = queue.current;
        if (_bytes <= 0) {
          if (listDetails) return;
          throw const FormatException('脚本批量响应超过限制');
        }
        // Reserve the allowance before yielding so concurrent lookups
        // cannot each claim all of the remaining bytes.
        final budget = listDetails
            ? (_bytes - reserved).clamp(0, 1024 * 1024)
            : _bytes.clamp(1, 2 * 1024 * 1024);
        if (budget == 0) return;
        final Document response;
        if (listDetails) {
          reserved += budget;
          try {
            response = await withoutDocumentRetries(
              () => fetch(request, budget, active),
            );
          } on RemoteFailure catch (error) {
            active.check();
            if (error.kind == FailureKind.cancelled) rethrow;
            if (error.status == 429 || error.status == 503) {
              _remaining = 0;
              throttled = true;
              return;
            }
            continue;
          } on FormatException {
            active.check();
            continue;
          } finally {
            reserved -= budget;
          }
        } else {
          response = await fetch(request, budget, active);
        }
        active.check();
        if (response.uri != request.uri || !approved(response.uri)) {
          throw const RequestCancelled();
        }
        _bytes -= response.bytes.length;
        if (_bytes < 0) {
          if (listDetails) return;
          throw const FormatException('脚本批量响应超过限制');
        }
        replies[request.targetKey] = response;
      }
    }

    try {
      try {
        await Future.wait([
          for (var i = 0; i < 3; i++) run(),
        ], eagerError: true);
      } on RequestCancelled {
        if (!timedOut) rethrow;
        _remaining = 0;
      }
      token.check();
      for (final entry in targets.entries) {
        final response = replies[entry.value.targetKey];
        if (response == null) {
          documents[LegadoNeedsDocument(entry.key).skipped] = '1';
          continue;
        }
        if (!approved(response.uri)) throw const RequestCancelled();
        documents[entry.key] = response.legadoText;
        if (job.source.legado!.readsResponses) {
          documents[LegadoNeedsDocument(entry.key).metadata] =
              legadoResponseMetadata(job.source, response, approved);
        }
      }
    } finally {
      timer?.cancel();
      unlink();
      active.cancel();
    }
  }
}

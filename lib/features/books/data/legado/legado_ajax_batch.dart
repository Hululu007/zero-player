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
  int _remaining = 20;
  int _bytes = 3 * 1024 * 1024;

  Future<void> load(
    LegadoJob job,
    List<String> addresses,
    Map<String, String> documents,
    CancellationToken token, {
    bool catalogStep = false,
    required bool Function(Uri) approved,
    required BookRequestGuard? guard,
    required Future<Document> Function(LegadoRequest, int, CancellationToken)
    fetch,
  }) async {
    token.check();
    final declared = catalogStep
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
      final request = LegadoRequest.parse(
        job.source,
        job.uri,
        address,
        key: job.query,
        page: job.page,
      );
      if (request.web != null ||
          request.json != null ||
          request.form != null ||
          !approved(request.uri)) {
        throw const FormatException('请确认书源权限，批量请求仅支持本站 GET');
      }
      guard?.call(request.uri, request.targetKey);
      targets[address] = request;
      requests[request.targetKey] = request;
    }

    final replies = <String, Document>{};
    final queue = requests.values.iterator;
    final active = CancellationToken();
    final unlink = token.listen(active.cancel);
    Future<void> run() async {
      while (queue.moveNext()) {
        active.check();
        final request = queue.current;
        if (_bytes <= 0) throw const FormatException('脚本批量响应超过限制');
        final response = await fetch(
          request,
          _bytes.clamp(1, 2 * 1024 * 1024),
          active,
        );
        active.check();
        if (response.uri != request.uri || !approved(response.uri)) {
          throw const RequestCancelled();
        }
        _bytes -= response.bytes.length;
        if (_bytes < 0) throw const FormatException('脚本批量响应超过限制');
        replies[request.targetKey] = response;
      }
    }

    try {
      await Future.wait([for (var i = 0; i < 3; i++) run()], eagerError: true);
      token.check();
      for (final entry in targets.entries) {
        final response = replies[entry.value.targetKey]!;
        if (!approved(response.uri)) throw const RequestCancelled();
        documents[entry.key] = response.legadoText;
        if (job.source.legado!.readsResponses) {
          documents[LegadoNeedsDocument(entry.key).metadata] =
              legadoResponseMetadata(job.source, response, approved);
        }
      }
    } finally {
      unlink();
      active.cancel();
    }
  }
}

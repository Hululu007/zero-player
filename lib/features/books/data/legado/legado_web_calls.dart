part of 'legado_client.dart';

extension _LegadoWebCalls on LegadoBookClient {
  // Replay this one script invocation with a string result. Never inherit
  // the search site's temporary grant or its POST data.
  Future<String> _renderCall(
    LegadoJob job,
    LegadoNeedsDocument pending,
    CancellationToken token,
    BookRequestGuard? guard,
    Map<Uri, Document> documents,
  ) async {
    final source = job.source;
    final render = pending.render!;
    final allowed = allowPage;
    if (!source.hasLegadoWeb ||
        !source.legado!.callsWebView ||
        allowed == null ||
        pending.address.contains(RegExp(r'[\x00-\x1f{}\\]'))) {
      throw const FormatException('当前书源未声明后台页面解析');
    }
    final target = source.resolve(job.uri, pending.address);
    void check(Uri uri, String? reference) {
      token.check();
      if (uri.origin != source.endpoint.origin || !allowed(source, uri)) {
        throw const FormatException('请在书源管理中确认后台页面解析');
      }
      guard?.call(uri, reference);
    }

    check(target, null);
    Document input;
    if (render.html.isNotEmpty) {
      final bytes = utf8.encode(render.html);
      if (bytes.length > 2 * 1024 * 1024) {
        throw const FormatException('后台页面内容过长');
      }
      input = Document(target, bytes, contentType: 'text/html; charset=utf-8');
    } else if (render.cacheFirst && documents.containsKey(target)) {
      input = documents[target]!;
    } else {
      final request = LegadoRequest.parse(source, job.uri, target.toString());
      if (request.reference.isNotEmpty || request.uri != target) {
        throw const FormatException('后台页面仅支持本站公开地址');
      }
      input = await _fetch(
        source,
        request,
        token,
        requestGuard: check,
        allowRedirects: false,
      );
      check(input.uri, null);
      if (input.uri != target ||
          input.contentType?.startsWith('image/') == true) {
        throw const FormatException('后台页面未返回可解析的文字');
      }
      documents[target] = input;
    }
    final result = await renderLegadoDocument(
      network,
      source,
      input,
      LegadoWebOptions(render.script, 0),
      token,
      maxBytes: 2 * 1024 * 1024,
      allowResources: true,
      allowed: allowed,
      requestGuard: check,
    );
    check(result.uri, null);
    return result.text;
  }
}

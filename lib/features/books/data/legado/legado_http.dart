part of 'legado_client.dart';

/// Only the successful details path can create this value. It is never
/// serialized with a Book or exposed to JavaScript or the response cache.
final class LegadoDetailPage {
  LegadoDetailPage._(BookSource source, this._book, this._document)
    : _fingerprint = bookDownloadSourceFingerprint(source);

  final String _fingerprint;
  final Book _book;
  final Document _document;
  final _age = Stopwatch()..start();
  bool _used = false;

  Document? _take(
    BookSource source,
    Book book,
    LegadoRequest request,
    BookRequestGuard? guard,
    CancellationToken token,
  ) {
    if (_used) return null;
    _used = true;
    token.check();
    if (_age.elapsed >= const Duration(seconds: 30) ||
        !identical(book, _book) ||
        _fingerprint != bookDownloadSourceFingerprint(source) ||
        _document.uri != request.uri ||
        _document.uri.origin != source.endpoint.origin ||
        request.reference != book.request ||
        guard == null) {
      return null;
    }
    guard(request.uri, request.targetKey);
    token.check();
    return _document;
  }
}

extension _LegadoHttp on LegadoBookClient {
  void _requireResponseScript(BookSource site, BookSource owner, Uri target) {
    if (site.endpoint.origin != target.origin ||
        !identical(site, owner) ||
        allowPage?.call(owner, target) != true) {
      throw const FormatException('请在书源管理中确认本站响应脚本');
    }
  }

  Future<Document> _responseBody(
    BookSource source,
    BookSource owner,
    LegadoRequest request,
    Document document,
    CancellationToken token,
    int maxBytes, {
    String query = '',
    int page = 1,
    Book? book,
    BookChapter? chapter,
    Map<String, String>? bindings,
  }) async {
    void check() {
      token.check();
      _requireResponseScript(source, owner, document.uri);
    }

    check();
    if (document.contentType?.toLowerCase().startsWith('image/') == true) {
      throw const FormatException('响应脚本只支持文字');
    }
    // This is a local transformation. Do not replay script requests from
    // within a response handler, which could re-enter the same handler.
    final LegadoPage result;
    try {
      result = await runLegadoJob(
        LegadoJob(
          source,
          document.uri,
          LegadoOperation.responseBody,
          input: document.legadoText,
          address: request.bodyScript,
          variables: bindings ?? const {},
          query: query,
          page: page,
          book: book,
          chapter: chapter,
        ),
        token,
        allowRuleCipher: true,
      );
    } on LegadoNeedsDocument {
      throw const FormatException('响应脚本不能发起附加请求');
    }
    check();
    final bytes = utf8.encode(result.content);
    if (bytes.length > maxBytes) throw const FormatException('处理后的响应超过大小限制');
    bindings?.addAll(result.variables);
    return Document(
      document.uri,
      bytes,
      contentType: 'text/plain; charset=utf-8',
      statusCode: document.statusCode,
    );
  }

  Future<Document> _requestDocument(
    BookSource source,
    LegadoRequest request,
    CancellationToken token, {
    int maxBytes = 2 * 1024 * 1024,
    bool allowRedirects = true,
    bool media = false,
    BookRequestGuard? requestGuard,
    DocumentProbe? probe,
    bool captureRedirect = false,
    LegadoCookieRequest? cookies,
    required Map<String, String> dynamicHeaders,
  }) {
    final client = cookies == null
        ? network
        : DocumentClient.withSiteCookies(network, cookies);
    final uri = source.requestTarget(request.uri, media: media);
    requestGuard?.call(uri, request.targetKey);
    final sameOrigin =
        HeaderPolicy.origin(source.endpoint) == HeaderPolicy.origin(uri);
    final headers = sameOrigin
        ? request.withSourceHeaders(dynamicHeaders)
        : const <String, String>{};
    if (!sameOrigin && (request.json != null || request.form != null)) {
      throw const FormatException('Legado POST 仅支持来源同源地址');
    }
    if (request.json case final Map<String, Object?> body) {
      return client.postJson(
        uri,
        body,
        headers: headers,
        captureRedirect: captureRedirect,
        maxBytes: maxBytes,
        cancellation: token,
      );
    }
    if (request.form case final Map<String, String> body) {
      return client.postForm(
        uri,
        body,
        headers: headers,
        captureRedirect: captureRedirect,
        maxBytes: maxBytes,
        cancellation: token,
        encoding: request.encoding,
      );
    }
    return client.get(
      uri,
      probe: probe,
      headers: headers,
      maxBytes: maxBytes,
      networkTimeout: const Duration(seconds: 12),
      cancellation: token,
      validateTarget: (target) {
        source.requestTarget(target, media: media);
        requestGuard?.call(target, null);
      },
      mapRedirect: allowRedirects
          ? null
          : (_) => throw const FormatException('当前书源请求不允许重定向'),
    );
  }
}

LegadoRequest _stored(
  BookSource source,
  Uri uri,
  String reference, {
  bool media = false,
}) {
  final safe = source.requestTarget(uri, media: media);
  final request = LegadoRequest.parse(
    source,
    safe,
    reference.isEmpty ? '$safe' : reference,
    media: media,
  );
  if (request.uri != safe) throw const FormatException('已保存的 Legado 请求地址不一致');
  return request;
}

LegadoRequest? _link(BookSource source, Uri base, String raw, int page) {
  try {
    return LegadoRequest.parse(source, base, raw, page: page);
  } on FormatException {
    return null;
  }
}

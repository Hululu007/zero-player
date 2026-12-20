part of 'legado_client.dart';

typedef LegadoPageSink = void Function(Book book, LegadoDetailPage page);

/// A single-use response handed from search to details or details to TOC.
/// HTML never becomes part of a Book, a script variable or the disk cache.
final class LegadoDetailPage {
  LegadoDetailPage._(
    BookSource source,
    this._book,
    this._document, {
    LegadoDetailScope? prepared,
    this._queries,
    this._located,
    this._resolvedToc,
  }) : _fingerprint = bookDownloadSourceFingerprint(source) {
    final remaining = LegadoDetailScope.pageLimit - _document.bytes.length;
    if (prepared != null &&
        prepared.bytes <= remaining &&
        (_queries?.reserve(prepared.bytes) ?? true)) {
      _prepared = prepared;
    } else {
      _prepared = null;
    }
  }

  final String _fingerprint;
  late final LegadoDetailScope? _prepared;
  final Book _book;
  final Document _document;
  final _DetailQueries? _queries;
  final Book? _located;
  final String? _resolvedToc;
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
        request.reference != (_located ?? book).request ||
        guard == null) {
      return null;
    }
    guard(request.uri, request.targetKey);
    token.check();
    return _document;
  }
}

/// A catalogue may itself contain the chapter. Keep a small number of
/// responses for this opening only, never serialized as book or chapter data.
final class LegadoCatalogPages {
  LegadoCatalogPages._(BookSource source, this._book)
    : _fingerprint = bookDownloadSourceFingerprint(source);

  final Book _book;
  final String _fingerprint;
  final _age = Stopwatch()..start();
  final _pages = <String, Document>{};
  int _remaining = 2 * 1024 * 1024;

  void _remember(LegadoRequest request, Document page, List<BookChapter> rows) {
    if (request.uri != page.uri ||
        request.web != null ||
        request.bodyScript.isNotEmpty ||
        request.zip ||
        page.statusCode != 200 ||
        page.bytes.isEmpty ||
        page.bytes.length > _remaining ||
        _pages.length >= 4 ||
        !rows.any(
          (row) => row.uri == request.uri && row.request == request.reference,
        )) {
      return;
    }
    _remaining -= page.bytes.length;
    _pages[request.targetKey] = page;
  }

  Document? _take(
    LegadoBookClient client,
    BookSource source,
    Book? book,
    LegadoRequest request,
    BookRequestGuard? guard,
    CancellationToken token,
  ) {
    token.check();
    if (!_pages.containsKey(request.targetKey)) return null;
    if (guard == null ||
        !identical(book, _book) ||
        _age.elapsed >= const Duration(seconds: 30) ||
        _fingerprint != bookDownloadSourceFingerprint(source) ||
        request.uri.origin != source.endpoint.origin ||
        client.siteCookies?.call(source, book) != null) {
      _pages.clear();
      return null;
    }
    final page = _pages.remove(request.targetKey);
    if (page == null || page.uri != request.uri) return null;
    guard(request.uri, request.targetKey);
    token.check();
    return page;
  }
}

extension _LegadoHttp on LegadoBookClient {
  // AnalyzeRule.refreshTocUrl skips loading details again when already
  // opening from book info. Other update scripts can change the request.
  bool _canShareDetails(BookSource source) {
    final script = (source.legado!.evaluationRules['preUpdateJs'] ?? '').trim();
    return script.isEmpty ||
        RegExp(r'^java\s*\.\s*refreshTocUrl\s*\(\s*\)\s*;?$').hasMatch(script);
  }

  Future<List<Book>> _openAddress(
    BookSource source,
    Uri address,
    CancellationToken token, {
    bool allowNetworkExpansion = true,
    LegadoPageSink? onSearchPage,
  }) async {
    if (!source.acceptsBookAddress(address)) return [];
    final safe = source.requestTarget(address);
    final match = await _run(
      LegadoJob(source, safe, LegadoOperation.matchBookUrl),
      token,
    );
    if (!match.matches) return [];
    final request = LegadoRequest.parse(source, source.endpoint, '$safe');
    final document = await _fetch(
      source,
      request,
      token,
      allowRedirects: allowNetworkExpansion,
    );
    final result = await _run(
      LegadoJob(
        source,
        document.uri,
        LegadoOperation.details,
        input: document.legadoText,
      ),
      token,
      allowDiscoveryNetworkExpansion: allowNetworkExpansion,
    );
    _offerSearchPage(
      source,
      request,
      document,
      result,
      onSearchPage,
      _resultReference(source, request, document),
    );
    return result.books;
  }

  // A redirect ends the original request. The returned URL cannot inherit
  // the original form, request headers, or URL rewrite script.
  String _resultReference(
    BookSource source,
    LegadoRequest request,
    Document page,
  ) => source.kind == BookKind.text && request.uri != page.uri
      ? ''
      : request.reference;

  void _offerSearchPage(
    BookSource source,
    LegadoRequest request,
    Document document,
    LegadoPage parsed,
    LegadoPageSink? offer,
    String ref,
  ) {
    if (offer == null ||
        source.kind != BookKind.text ||
        source.format != BookFormat.html ||
        source.legado!.webFile ||
        request.zip ||
        document.statusCode != 200 ||
        request.uri.origin != source.endpoint.origin ||
        document.uri.origin != source.endpoint.origin ||
        document.bytes.isEmpty ||
        document.bytes.length > LegadoDetailScope.pageLimit) {
      return;
    }
    for (final book in parsed.books) {
      if (book.uri == document.uri && book.request == ref) {
        // A list containing a single link back to itself is still a list.
        // Only a detail parser can attest that it populated the book fields.
        final spec = source.legado!;
        final prepared =
            !spec.usesBookState &&
            !spec.sharesVariable &&
            !spec.usesCache &&
            !source.readingQueries.isNotEmpty &&
            siteCookies?.call(source, book) == null;
        offer(
          book,
          LegadoDetailPage._(
            source,
            book,
            document,
            prepared: prepared ? parsed.preparedDetails : null,
          ),
        );
        return;
      }
    }
  }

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
    Map<String, String>? catalogBindings,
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
          catalogVariables: catalogBindings,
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
    if (catalogBindings != null) {
      catalogBindings
        ..clear()
        ..addAll(result.catalogVariables);
    }
    return Document(
      document.uri,
      bytes,
      contentType: 'text/plain; charset=utf-8',
      statusCode: document.statusCode,
    );
  }

  bool _allowListDetail(BookSource source, Uri uri) {
    if (!legadoPublicPage(
      source,
      uri,
      (target) => allowPage?.call(source, target) == true,
    )) {
      return false;
    }
    try {
      _checkPublicTarget(uri);
      return true;
    } on FormatException {
      return false;
    }
  }

  void _checkPublicTarget(Uri target) {
    if (LegadoDownloads._unsafe.hasMatch(Uri.decodeComponent(target.path)) ||
        target.queryParametersAll.entries.any(
          (e) =>
              LegadoDownloads._unsafe.hasMatch(e.key) ||
              e.value.any(LegadoDownloads._unsafe.hasMatch),
        )) {
      throw const FormatException('搜索结果不能跳转到账号或操作地址');
    }
  }

  Future<void> _inspectSearchPost(
    LegadoJob job,
    LegadoNeedsDocument pending,
    LegadoRequest request,
    LegadoSearchSession? session,
    CancellationToken token,
    bool Function(Uri) approved,
    Map<String, String> documents,
  ) async {
    if (session == null || job.operation != LegadoOperation.address) {
      throw const FormatException('脚本提交表单仅限已确认的搜索入口');
    }
    bool allowed(Uri uri) {
      _checkPublicTarget(uri);
      return approved(uri);
    }

    session.beginPost(request, allowed);
    final response = await session.load(
      request,
      (site) => _fetch(
        site,
        request,
        token,
        search: session,
        formRedirect: allowed,
        allowRedirects: false,
      ),
      helper: true,
    );
    token.check();
    session.authorize?.call(job.source);
    if (response.uri != request.uri || !allowed(response.uri)) {
      throw const RequestCancelled();
    }
    documents[pending.metadata] = legadoResponseMetadata(
      job.source,
      response,
      allowed,
      originalLocation: true,
    );
    documents[pending.key] = response.legadoText;
    if (response.statusCode != 200) session.expectPostResult(allowed);
  }

  Future<Document> _followSearchForm(
    BookSource source,
    LegadoRequest request,
    Document document,
    CancellationToken token,
    LegadoSearchSession search,
    bool Function(Uri) formRedirect, {
    Book? book,
    BookRequestGuard? requestGuard,
    required int maxBytes,
  }) async {
    token.check();
    search.authorize?.call(source);
    final target = legadoResponseLocation(source, document, formRedirect);
    if (target == null) throw const FormatException('搜索结果跳转地址不可用');
    _checkPublicTarget(target);
    // Only the approved site's public result URL survives the POST.
    // Never carry the form, request options or headers to a redirect.
    final next = LegadoRequest.parse(
      source,
      source.endpoint,
      target.toString(),
    );
    if (next.uri != target || next.reference.isNotEmpty) {
      throw const FormatException('搜索跳转不能包含额外请求选项');
    }
    final result = await search.load(
      next,
      (site) => _fetch(
        site,
        next,
        token,
        allowRedirects: false,
        search: search,
        book: book,
        requestGuard: (uri, reference) {
          if (uri != target || !formRedirect(uri)) {
            throw const RequestCancelled();
          }
          requestGuard?.call(uri, reference);
        },
        maxBytes: maxBytes,
      ),
      helper: true,
    );
    token.check();
    search.authorize?.call(source);
    if (!formRedirect(result.uri) || result.uri != target) {
      throw const RequestCancelled();
    }
    search.markRedirect(request);
    return result;
  }

  Future<void> _resolveScriptDocument(
    LegadoJob job,
    LegadoNeedsDocument pending,
    CancellationToken token,
    Map<String, String> documents,
    LegadoSearchSession? session,
    BookRequestGuard? requestGuard,
    bool Function(Uri) approved,
    _ReadingRequests reading,
  ) async {
    final request =
        session?.parse(pending.address, job.query, job.page) ??
        LegadoRequest.parse(
          job.source,
          job.uri,
          pending.address,
          key: job.query,
          page: job.page,
        );
    if (session == null && (request.form != null || request.json != null)) {
      await reading.resolve(pending, request, documents, token);
      return;
    }
    if (pending.mode == 'post') {
      await _inspectSearchPost(
        job,
        pending,
        request,
        session,
        token,
        approved,
        documents,
      );
      return;
    }
    final probe = switch (pending.mode) {
      'head' => DocumentProbe.head,
      'get' when approved(request.uri) => DocumentProbe.get,
      _ => null,
    };
    if (probe != null && !approved(request.uri)) {
      throw const FormatException('请在书源管理中确认脚本读取本站响应信息');
    }
    if ((pending.mode == 'head' || pending.mode == 'get') &&
        (request.form != null || request.json != null)) {
      throw const FormatException('Legado 脚本辅助请求不支持提交表单');
    }
    Future<Document> fetch(BookSource site) => _fetch(
      site,
      request,
      token,
      requestGuard: requestGuard,
      search: session,
      book: job.book,
      probe: probe,
      formRedirect:
          pending.mode == 'connect' &&
              session != null &&
              identical(site, job.source) &&
              job.source.legado!.scriptedSearchPost &&
              approved(request.uri)
          ? approved
          : null,
      allowRedirects:
          job.operation != LegadoOperation.downloads &&
          identical(site, job.source),
    );
    final response = session == null
        ? await fetch(job.source)
        : await session.load(request, fetch, helper: true, probe: probe);
    token.check();
    if (session == null &&
        pending.mode == 'ajax' &&
        requestGuard != null &&
        (job.operation == LegadoOperation.details ||
            job.operation == LegadoOperation.toc &&
                job.page == 1 &&
                job.address.isEmpty)) {
      reading.detailQueries?.rememberGet(this, job.source, request, response);
    }
    documents[pending.key] = response.legadoText;
    if (approved(request.uri) && approved(response.uri)) {
      documents[pending.metadata] = legadoResponseMetadata(
        job.source,
        response,
        (target) {
          if (!approved(target)) return false;
          requestGuard?.call(target, null);
          return true;
        },
      );
    } else if (probe != null) {
      throw const RequestCancelled();
    }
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
    Future<Document> send() {
      if (request.json case final body?) {
        return client.postJson(
          uri,
          body,
          headers: headers,
          captureRedirect: captureRedirect,
          maxBytes: maxBytes,
          cancellation: token,
        );
      }
      if (request.formFields case final body?) {
        return client.postFormFields(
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
        retryRateLimit: source.kind != BookKind.text,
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

    return source.kind == BookKind.text && !media
        ? NetworkTargetPolicy.withSystemAddressOrder(uri, send)
        : send();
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

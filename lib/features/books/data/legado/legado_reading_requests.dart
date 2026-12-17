part of 'legado_client.dart';

typedef LegadoReadingApproval = bool Function(Uri)? Function(BookSource, Book?);

/// Travels only with the one-use detail page, never with a serialized book.
/// The latest-chapter script may already have read the exact TOC form.
final class _DetailQueries {
  _DetailQueries(this._remaining);
  int _remaining;
  final _saved = <String, Document>{};

  void remember(LegadoRequest request, Document page) {
    if (request.hasRequestHeaders ||
        page.bytes.isEmpty ||
        page.bytes.length > _remaining ||
        _saved.length >= 3) {
      return;
    }
    _remaining -= page.bytes.length;
    _saved[request.targetKey] = page;
  }

  Document? match(LegadoRequest request) =>
      request.hasRequestHeaders ? null : _saved[request.targetKey];

  Document? catalog(
    LegadoBookClient client,
    BookSource source,
    Book book,
    LegadoRequest request,
    BookRequestGuard? guard,
    CancellationToken token,
  ) {
    token.check();
    final page = match(request);
    if (page == null ||
        guard == null ||
        page.uri != request.uri ||
        page.bytes.length > bookChapterCatalogPageBytes ||
        client.readingApproval?.call(source, book)?.call(request.uri) != true ||
        client.siteCookies?.call(source, book) != null) {
      return null;
    }
    guard(request.uri, request.targetKey);
    token.check();
    return page;
  }
}

/// Only script helper calls use this path. The regular search form and
/// declarative book/chapter URL options retain their own behavior.
final class _ReadingRequests {
  _ReadingRequests(this.client, this.job, this.guard, this.detailQueries)
    : allowed = client.readingApproval?.call(job.source, job.book);
  final _DetailQueries? detailQueries;
  final LegadoBookClient client;
  final LegadoJob job;
  final BookRequestGuard? guard;
  final bool Function(Uri)? allowed;
  final _completed = <String, Document>{};

  bool accepts(LegadoRequest request) {
    final source = job.source;
    final data = request.form ?? request.json;
    if (allowed == null ||
        data is! Map<String, Object?> ||
        !request.simpleForm ||
        request.zip ||
        request.web != null ||
        request.bodyScript.isNotEmpty ||
        job.uri.origin != source.endpoint.origin ||
        !allowed!(request.uri)) {
      return false;
    }
    bool matches(LegadoQueryScope scope) => source.readingQueries.accepts(
      scope,
      source.endpoint,
      request.uri,
      data,
    );
    return switch (job.operation) {
      LegadoOperation.books => matches(
        job.discovery && (source.legado!.rules['exploreList'] ?? '').isNotEmpty
            ? LegadoQueryScope.explore
            : LegadoQueryScope.search,
      ),
      LegadoOperation.details => matches(LegadoQueryScope.details),
      LegadoOperation.toc =>
        matches(LegadoQueryScope.toc) ||
            job.page == 1 &&
                job.address.isEmpty &&
                matches(LegadoQueryScope.details),
      LegadoOperation.content ||
      LegadoOperation.subContent => matches(LegadoQueryScope.content),
      _ => false,
    };
  }

  Future<Document> submit(
    LegadoRequest request,
    int limit,
    CancellationToken token,
  ) async {
    final source = job.source;
    void check() {
      token.check();
      if (!accepts(request)) throw const RequestCancelled();
      guard?.call(request.uri, request.targetKey);
    }

    check();
    final key = request.targetKey;
    final prior =
        _completed[key] ??
        (detailQueries != null &&
                client.siteCookies?.call(source, job.book) == null
            ? detailQueries?.match(request)
            : null);
    if (prior != null && prior.bytes.length <= limit) return prior;
    if (source.legado!.concurrentRate != null) {
      await waitForLegadoRate(client.network, source, token);
      check();
    }
    // Do not attach temporary site cookies or run header scripts. Only
    // approved, static public headers and a fixed XHR marker can accompany
    // the numeric form or JSON body. No implicit follow or retry.
    final headers = {
      ...legadoHeaders(source.legado!.headers, source.endpoint),
      if (request.headers['X-Requested-With'] == 'XMLHttpRequest')
        'X-Requested-With': 'XMLHttpRequest',
    };
    final form = request.form;
    final response = form != null
        ? await client.network.postForm(
            request.uri,
            form,
            headers: headers,
            encoding: request.encoding,
            maxBytes: limit,
            cancellation: token,
          )
        : await client.network.postJson(
            request.uri,
            request.json!,
            headers: headers,
            maxBytes: limit,
            cancellation: token,
          );
    check();
    if (response.uri != request.uri || response.statusCode != 200) {
      throw const FormatException('书目和正文查询不支持跳转');
    }
    _completed[key] = response;
    if (job.operation == LegadoOperation.details) {
      detailQueries?.remember(request, response);
    }
    return response;
  }

  Future<void> resolve(
    LegadoNeedsDocument pending,
    LegadoRequest request,
    Map<String, String> documents,
    CancellationToken token,
  ) async {
    if (!const {'ajax', 'connect', 'post'}.contains(pending.mode) ||
        !accepts(request)) {
      // A latest-chapter or cover lookup must not hide a valid title and URL.
      if (job.operation == LegadoOperation.details &&
          !documents.containsKey(pending.skipped)) {
        documents[pending.skipped] = '1';
        return;
      }
      throw const FormatException('脚本查询需要在书源管理中允许本站书目和正文查询，且只能提交已声明的阅读编号');
    }
    try {
      final response = await submit(request, 2 * 1024 * 1024, token);
      documents[pending.key] = response.legadoText;
      if (job.source.legado!.readsResponses) {
        documents[pending.metadata] = legadoResponseMetadata(
          job.source,
          response,
          allowed!,
        );
      }
    } on RemoteFailure catch (error) {
      token.check();
      if (job.operation != LegadoOperation.details ||
          error.kind == FailureKind.cancelled ||
          documents.containsKey(pending.skipped)) {
        rethrow;
      }
      documents[pending.skipped] = '1';
    }
  }
}

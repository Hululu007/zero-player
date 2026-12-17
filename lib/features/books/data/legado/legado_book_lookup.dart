part of 'legado_client.dart';

/// A repository grants this capability for one opening, tied to one title
/// and one source revision. Only a failure of the book request can trigger it.
final class LegadoBookLookup {
  LegadoBookLookup(this._find, this._check);
  final Future<Book> Function() _find;
  final void Function(Book) _check;
  RemoteFailure? _failure;

  Future<Document> _watch(Future<Document> request) async {
    try {
      return await request;
    } on RemoteFailure catch (error) {
      if (error.kind == FailureKind.http &&
          (error.status == 404 || error.status == 410)) {
        _failure = error;
      }
      rethrow;
    }
  }

  bool _missing(RemoteFailure error) => identical(error, _failure);
}

typedef _CatalogOpening = ({
  LegadoRequest request,
  Document? document,
  _DetailQueries? queries,
  Map<String, String> variables,
  Book? located,
});

extension _LegadoLookup on LegadoBookClient {
  Future<({Book book, LegadoDetailPage? page})> _findBook(
    BookSource source,
    Book original,
    LegadoBookLookup lookup,
    CancellationToken token,
    BookRequestGuard guard, {
    required bool failed,
  }) async {
    lookup._check(original);
    final hit = await lookup._find();
    lookup._check(hit);
    if (hit.title != original.title ||
        hit.author != original.author ||
        hit.sourceId != original.sourceId ||
        hit.uri.origin != source.endpoint.origin ||
        failed && hit.id == original.id) {
      throw const FormatException('未找到可用的新书籍地址，已保留原目录');
    }
    final candidate = Book.fromJson({
      ...hit.toJson(),
      'variables': {...original.variables, ...hit.variables},
    });
    LegadoDetailPage? page;
    final updated = await _details(
      source,
      candidate,
      token,
      requestGuard: guard,
      verifyIdentity: true,
      onPage: (p) => page = p,
    );
    lookup._check(updated);
    return (book: updated, page: page);
  }

  Future<_CatalogOpening> _catalogOpening(
    BookSource source,
    Book book,
    LegadoRequest first,
    CancellationToken token,
    BookRequestGuard? guard,
    LegadoBookLookup? lookup,
    LegadoDetailPage? page,
  ) async {
    final prior = page?._located;
    if (prior != null && lookup != null && identical(page?._book, book)) {
      lookup._check(prior);
      final request = _stored(source, prior.uri, prior.request);
      final document = page?._take(source, book, request, guard, token);
      if (document != null) {
        return (
          request: request,
          document: document,
          queries: page?._queries,
          variables: prior.variables,
          located: prior,
        );
      }
    }
    final previous = prior == null
        ? page?._take(source, book, first, guard, token)
        : null;
    if (previous != null || lookup == null || guard == null) {
      return (
        request: first,
        document: previous,
        queries: previous != null ? page?._queries : null,
        variables: book.variables,
        located: null,
      );
    }
    try {
      final document = await _fetch(
        source,
        first,
        token,
        page: 1,
        book: book,
        maxBytes: bookChapterCatalogPageBytes,
        requestGuard: guard,
        lookup: lookup,
      );
      return (
        request: first,
        document: document,
        queries: null,
        variables: book.variables,
        located: null,
      );
    } on RemoteFailure catch (error) {
      if (!lookup._missing(error)) rethrow;
      final recovered = await _findBook(
        source,
        book,
        lookup,
        token,
        guard,
        failed: true,
      );
      final remote = recovered.book;
      final request = _stored(source, remote.uri, remote.request);
      final document = recovered.page?._take(
        source,
        remote,
        request,
        guard,
        token,
      );
      return (
        request: request,
        document: document,
        queries: recovered.page?._queries,
        variables: remote.variables,
        located: remote,
      );
    }
  }

  Future<Book> _details(
    BookSource source,
    Book book,
    CancellationToken token, {
    BookRequestGuard? requestGuard,
    void Function(LegadoDetailPage)? onPage,
    LegadoDetailPage? searchPage,
    LegadoBookLookup? lookup,
    bool verifyIdentity = false,
  }) async {
    final rules = source.legado!.rules;
    if (!rules.keys.any((key) => key.startsWith('info'))) {
      if (searchPage != null && _canShareDetails(source)) {
        onPage?.call(searchPage);
      }
      return book;
    }
    final request = _stored(source, book.uri, book.request);
    final Document document;
    try {
      document =
          searchPage?._take(source, book, request, requestGuard, token) ??
          await _fetch(
            source,
            request,
            token,
            book: book,
            requestGuard: requestGuard,
            lookup: lookup,
          );
    } on RemoteFailure catch (failure) {
      if (lookup == null || !lookup._missing(failure) || requestGuard == null) {
        rethrow;
      }
      final recovered = await _findBook(
        source,
        book,
        lookup,
        token,
        requestGuard,
        failed: true,
      );
      final updated = book.withDetails(recovered.book, canRename: false);
      if (recovered.page case final page?) {
        onPage?.call(
          LegadoDetailPage._(
            source,
            updated,
            page._document,
            page._queries,
            recovered.book,
          ),
        );
      }
      return updated;
    }
    final queries =
        onPage != null &&
            requestGuard != null &&
            source.legado!.headerScript.isEmpty &&
            readingApproval?.call(source, book) != null &&
            siteCookies?.call(source, book) == null
        ? _DetailQueries(2 * 1024 * 1024 - document.bytes.length)
        : null;
    final result = await _run(
      LegadoJob(
        source,
        document.uri,
        LegadoOperation.details,
        input: document.legadoText,
        book: book,
        address: book.request,
      ),
      token,
      requestGuard: requestGuard,
      detailQueries: queries,
    );
    final details = result.books.firstOrNull;
    if (verifyIdentity &&
        (details == null ||
            details.uri.origin != source.endpoint.origin ||
            details.title != book.title ||
            details.author.isNotEmpty && details.author != book.author)) {
      throw const FormatException('新地址的书名或作者不一致，已保留原目录');
    }
    if (details == null) return book;
    final text =
        source.kind == BookKind.text && source.format == BookFormat.html;
    final spec = source.legado!;
    final updated = book.withDetails(
      details,
      canRename: text ? spec.chapterFields['infoCanRename'] == '1' : null,
    );
    if (onPage != null &&
        text &&
        !spec.webFile &&
        !request.zip &&
        (verifyIdentity || _canShareDetails(source)) &&
        document.statusCode == 200 &&
        document.uri == book.uri &&
        document.uri.origin == source.endpoint.origin &&
        document.bytes.isNotEmpty &&
        document.bytes.length <= 2 * 1024 * 1024 &&
        request.reference == book.request) {
      onPage(LegadoDetailPage._(source, updated, document, queries));
    }
    return updated;
  }
}

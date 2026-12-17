part of 'legado_client.dart';

/// A repository grants this capability for one opening, tied to one title
/// and one source revision. Only a missing book page or an actual
/// preUpdateJs bridge call can trigger a search.
final class LegadoBookLookup {
  LegadoBookLookup(this._find, this._check);
  final Future<(Book, LegadoDetailPage?)> Function() _find;
  final void Function(Book) _check;
  RemoteFailure? _failure;
  Book? _located;

  Book? confirmedLocation(Book original) {
    _check(_located ?? original);
    return _located;
  }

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
  LegadoDetailPage? details,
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
    final (hit, direct) = await lookup._find();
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
    // Exact matches can be the search response itself. Validate the
    // single-use handoff against the actual hit before merging variables.
    final document = direct?._take(
      source,
      hit,
      _stored(source, hit.uri, hit.request),
      guard,
      token,
    );
    LegadoDetailPage? page;
    final updated = await _details(
      source,
      candidate,
      token,
      requestGuard: guard,
      searchPage: document == null
          ? null
          : LegadoDetailPage._(source, candidate, document),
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
    _CatalogOpening? moved;
    final prior = page?._located;
    if (prior != null && lookup != null && identical(page?._book, book)) {
      lookup._check(prior);
      final request = _stored(source, prior.uri, prior.request);
      final document = page?._take(source, book, request, guard, token);
      if (document != null) {
        moved = (
          request: request,
          document: document,
          details: page,
          variables: prior.variables,
          located: prior,
        );
      }
    }

    Future<_CatalogOpening> recover({required bool failed}) async {
      final result = await _findBook(
        source,
        book,
        lookup!,
        token,
        guard!,
        failed: failed,
      );
      final remote = result.book;
      final request = _stored(source, remote.uri, remote.request);
      final document = result.page?._take(
        source,
        remote,
        request,
        guard,
        token,
      );
      return (
        request: request,
        document: document,
        details: document == null ? null : result.page,
        variables: remote.variables,
        located: remote,
      );
    }

    var variables = moved?.variables ?? book.variables;
    if (source.kind == BookKind.text &&
        source.format == BookFormat.html &&
        source.legado!.rechecksBook) {
      // Only an actual bridge call inside the executed branch may send the
      // title. A prior recovery from details satisfies that call as well.
      final pre = await _run(
        LegadoJob(
          source,
          book.uri,
          LegadoOperation.preUpdate,
          book: book,
          variables: variables,
        ),
        token,
        requestGuard: guard,
        located: moved?.located,
        reGetBook: lookup == null || guard == null
            ? null
            : () async {
                final found = moved ??= await recover(failed: false);
                lookup._check(found.located!);
                return _lookupFields(found);
              },
      );
      variables = pre.variables;
    }
    if (moved case final active?) {
      return (
        request: active.request,
        document: active.document,
        details: active.details,
        variables: variables,
        located: active.located,
      );
    }
    final previous = prior == null
        ? page?._take(source, book, first, guard, token)
        : null;
    Document? document = previous;
    if (document == null && lookup != null && guard != null) {
      variables = Map.of(variables);
      try {
        document = await _fetch(
          source,
          first,
          token,
          page: 1,
          book: book,
          maxBytes: bookChapterCatalogPageBytes,
          webTarget: LegadoWebTarget.details,
          bindings: variables,
          requestGuard: guard,
          lookup: lookup,
        );
      } on RemoteFailure catch (error) {
        if (!lookup._missing(error)) rethrow;
        return recover(failed: true);
      }
    }
    return (
      request: first,
      document: document,
      details: previous == null ? null : page,
      variables: variables,
      located: null,
    );
  }

  Map<String, Object> _lookupFields(_CatalogOpening found) {
    final remote = found.located!;
    final address = legadoAddressPart(found.details?._resolvedToc ?? '');
    final toc = address.isEmpty ? remote.uri : remote.uri.resolve(address);
    return {
      'fields': {
        'bookUrl': remote.uri.toString(),
        'tocUrl':
            toc.scheme == 'https' &&
                toc.origin == remote.uri.origin &&
                toc.userInfo.isEmpty
            ? toc.toString()
            : remote.uri.toString(),
        'intro': remote.description,
        'coverUrl': remote.cover,
        'wordCount': remote.wordCount,
        'latestChapterTitle': remote.latestChapter,
        'kind': remote.legadoKind,
      },
      'variables': remote.variables,
    };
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
      if (searchPage != null && (verifyIdentity || _canShareDetails(source))) {
        onPage?.call(searchPage);
      }
      return book;
    }
    final request = _stored(source, book.uri, book.request);
    // bodyJs can unpack the detail page and bind its TOC identifier. Keep
    // the filtered response variables local until the book passes review.
    final bindings = <String, String>{};
    final Document document;
    try {
      final hit = searchPage?._take(source, book, request, requestGuard, token);
      if (hit != null &&
          searchPage!._prepared &&
          !verifyIdentity &&
          _canShareDetails(source) &&
          siteCookies?.call(source, book) == null) {
        onPage?.call(LegadoDetailPage._(source, book, hit, prepared: true));
        return book;
      }
      document =
          hit ??
          await _fetch(
            source,
            request,
            token,
            book: book,
            bindings: bindings,
            requestGuard: requestGuard,
            webTarget: LegadoWebTarget.details,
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
            queries: page._queries,
            located: recovered.book,
            resolvedToc: page._resolvedToc,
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
        variables: bindings,
        address: book.request,
      ),
      token,
      requestGuard: requestGuard,
      detailQueries: queries,
      resolveToc: verifyIdentity && source.legado!.rechecksBook,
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
      onPage(
        LegadoDetailPage._(
          source,
          updated,
          document,
          prepared: !verifyIdentity && result.preparedDetails,
          queries: queries,
          resolvedToc: result.links.firstOrNull,
        ),
      );
    }
    return updated;
  }
}

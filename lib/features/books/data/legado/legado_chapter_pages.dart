part of 'legado_client.dart';

extension _LegadoChapterPages on LegadoBookClient {
  // An extra chapter site has no general request capability. A stored
  // reference, a redirect or a script cannot turn it into another endpoint.
  Future<Document> _fetchChapter(
    BookSource source,
    Uri target,
    CancellationToken token,
    BookRequestGuard? guard,
  ) async {
    void check(Uri address) {
      token.check();
      if (address != target ||
          source.legado?.chapterSite?.accepts(address) != true ||
          allowChapter?.call(source, address) != true) {
        throw const FormatException('请在书源管理中确认正文站点');
      }
      guard?.call(address, null);
    }

    check(target);
    if (source.legado!.concurrentRate != null) {
      await waitForLegadoRate(network, source, token);
      check(target);
    }
    final document = await BookRequestLimits.of(network).request(
      source,
      token,
      () {
        check(target);
        return network.get(
          target,
          retryRateLimit: source.kind != BookKind.text,
          cancellation: token,
          maxBytes: 2 * 1024 * 1024,
          networkTimeout: const Duration(seconds: 12),
          validateTarget: check,
          mapRedirect: (_) => throw const FormatException('独立正文站不能跳转'),
        );
      },
      retryGet: true,
    );
    check(document.uri);
    return document;
  }

  Future<String> _readPages(
    BookSource source,
    BookChapter chapter,
    CancellationToken token, {
    Book? book,
    LegadoCatalogPages? catalogPages,
    BookRequestGuard? requestGuard,
    void Function(String)? onContentTitle,
    void Function(List<BookChapterSegment>)? onSegments,
  }) async {
    final supplement = source.hasLegadoSupplement;
    void checkSupplement() {
      token.check();
      if (supplement && allowPage?.call(source, source.endpoint) != true) {
        throw const FormatException('请在书源管理中确认章节补充内容规则');
      }
    }

    checkSupplement();
    final readTitle =
        onContentTitle != null &&
        source.legado!.chapterFields['contentTitle']?.isNotEmpty == true;
    final navigation = book != null && source.legado!.readsNavigation
        ? scriptMemory?.call(source, book)?.navigation(book, chapter)
        : null;
    Uri? permitted(Uri? address) =>
        address != null && allowPage?.call(source, address) == true
        ? address
        : null;

    final location = book != null && source.supportsLegadoLookup
        ? bookLocation?.call(source, book)
        : null;
    final separate = source.legado!.chapterSite != null;
    if (separate && chapter.request.isNotEmpty) {
      throw const FormatException('独立正文站不支持附加请求参数');
    }
    var next = separate
        ? LegadoRequest.chapter(source, chapter.uri.toString())
        : _stored(source, chapter.uri, chapter.request);
    final pages = BookChapterPages<LegadoRequest>();
    final keepImages = onSegments != null && source.kind == BookKind.text;
    final illustrations = <Uri>[];
    var indexed = false;
    var deferredCleanup = false;
    late final Document firstPage;
    var variables = Map.of(chapter.chapterVariables);
    var catalogVariables = Map.of(chapter.catalogVariables);
    Future<LegadoPage> evaluate(
      LegadoOperation operation,
      Uri uri,
      String input, {
      int page = 1,
    }) => _run(
      LegadoJob(
        source,
        uri,
        operation,
        tocUri: permitted(navigation?.toc),
        nextUri: permitted(navigation?.next),
        keepImages: keepImages,
        getNextPage: !indexed,
        variables: variables,
        catalogVariables: catalogVariables,
        input: operation == LegadoOperation.cleanContent
            ? firstPage.legadoText
            : input,
        cleanupText: operation == LegadoOperation.cleanContent ? input : null,
        page: page,
        book: book,
        chapter: chapter,
      ),
      token,
      chapterBookUri: location,
      requestGuard: requestGuard,
    );
    void append(LegadoPage result) {
      variables = Map.of(result.variables);
      catalogVariables = Map.of(result.catalogVariables);
      illustrations.addAll(result.illustrations);
      if (illustrations.length > BookResourceLimits.chapterImages) {
        throw const FormatException('章节插图数量超过限制');
      }
      if (result.content.isNotEmpty) pages.append(result.content);
    }

    Future<Document> load(
      LegadoRequest request, {
      bool continuation = true,
      int pageNumber = 1,
    }) {
      Future<Document> fetch() => separate
          ? _fetchChapter(source, request.uri, token, requestGuard)
          : _fetch(
              source,
              request,
              token,
              requestGuard: requestGuard,
              chapterPage: true,
              book: book,
              chapter: chapter,
              page: pageNumber,
              bindings: variables,
              catalogBindings: catalogVariables,
            );
      return continuation && request.form == null && request.json == null
          ? retryBookPage(token, fetch)
          : fetch();
    }

    // An explicit index is complete and already clipped at the following
    // chapter. Only prefetch plain, same-origin GETs. Consume in index order
    // so redirects, limits, variables and image positions still apply.
    final ready = <LegadoRequest, Document>{};
    bool plain(LegadoRequest request) =>
        request.reference.isEmpty &&
        request.uri.origin == source.endpoint.origin;
    if (!separate) {
      final page = catalogPages?._take(
        this,
        source,
        book,
        next,
        requestGuard,
        token,
      );
      if (page != null) ready[next] = page;
    }
    while (true) {
      token.check();
      final page = pages.begin(next.resourceKey);
      if (indexed &&
          !separate &&
          ready.isEmpty &&
          plain(next) &&
          source.legado!.concurrentRate == null) {
        final requests = [
          next,
          ...pages.pendingRequests.takeWhile(plain).take(2),
        ];
        if (requests.length > 1) {
          final responses = await Future.wait(requests.map(load));
          ready.addAll(Map.fromIterables(requests, responses));
        }
      }
      final document =
          ready.remove(next) ??
          await load(next, continuation: page > 1, pageNumber: page);
      token.check();
      pages.received(next.uri, document);
      if (document.contentType?.toLowerCase().startsWith('image/') == true) {
        throw const FormatException('章节仅提供图片，文本阅读器无法打开');
      }
      final result = await evaluate(
        LegadoOperation.content,
        document.uri,
        document.legadoText,
        page: page,
      );
      if (next.web != null && legadoLoadingMessage(result.content)) {
        throw const FormatException('网页仍在加载正文，请稍后重试');
      }
      if (result.content.isEmpty) {
        throw const FormatException('Legado 规则未提取到正文');
      }
      if (page == 1) {
        deferredCleanup =
            (supplement || result.links.isNotEmpty) &&
            (source.legado!.rules['replaceContent'] ?? '').isNotEmpty;
        if (supplement || readTitle || deferredCleanup) firstPage = document;
      }
      append(result);
      final more = pages.next(
        result.links
            .map(
              (link) => separate
                  ? LegadoRequest.chapter(
                      source,
                      document.uri.resolve(link).toString(),
                    )
                  : LegadoRequest.parse(
                      source,
                      document.uri,
                      link,
                      page: page + 1,
                    ),
            )
            .takeWhile(
              (request) =>
                  chapter.nextChapterId == null ||
                  BookChapter('', request.uri, request: request.reference).id !=
                      chapter.nextChapterId,
            ),
        (link) => link.resourceKey,
      );
      if (more == null) break;
      if (page == 1 &&
          pages.pendingRequests.isNotEmpty &&
          source.kind == BookKind.text &&
          legadoScriptMarker.hasMatch(
            source.legado!.rules['nextContent'] ?? '',
          )) {
        indexed = true;
      }
      next = more;
    }
    // On text sources subContent is text from the first response, even if
    // it looks like a URL. Resolve it only after all main pages succeeded.
    if (supplement) {
      checkSupplement();
      append(
        await evaluate(
          LegadoOperation.subContent,
          firstPage.uri,
          firstPage.legadoText,
        ),
      );
      checkSupplement();
    }
    var body = pages.text;
    if (deferredCleanup) {
      final cleaned = await evaluate(
        LegadoOperation.cleanContent,
        chapter.uri,
        body,
      );
      if (cleaned.content.isEmpty) throw const FormatException('净化后章节正文为空');
      body = cleaned.content;
    }
    token.check();
    if (keepImages && illustrations.isNotEmpty) {
      body = LegadoIllustrations.finish(
        source,
        body,
        illustrations,
        onSegments,
      );
    }
    // A failed later page must never rename the chapter.
    if (readTitle) {
      final title = await evaluate(
        LegadoOperation.contentTitle,
        firstPage.uri,
        firstPage.legadoText,
      );
      token.check();
      if (title.content.isNotEmpty) onContentTitle(title.content);
    }
    return body;
  }
}

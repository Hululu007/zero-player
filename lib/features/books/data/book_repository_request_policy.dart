part of 'books_repository.dart';

typedef _DirectTextLinks = ({
  List<Uri> links,
  String fingerprint,
  BookDownloadLease lease,
});

final class _BookPageResponses {
  final search = _PendingPages<Book, LegadoDetailPage>(4);
  final detail = _PendingPages<CancellationToken, LegadoDetailPage>(2);
  final catalog = _PendingPages<Book, LegadoCatalogPages>(2);

  void clear() {
    search.clear();
    detail.clear();
    catalog.clear();
  }
}

/// A search result can be opened under a new request token. Its page belongs
/// to that exact Book object, as do freshly loaded chapters on the same
/// catalogue page. Details and TOC share the opening token instead.
final class _PendingPages<K extends Object, V extends Object> {
  _PendingPages(this.limit);
  final int limit;
  final _pending =
      Map<
        K,
        ({V page, BookDownloadLease lease, void Function() detach})
      >.identity();

  void offer(K key, CancellationToken token, V page, BookDownloadLease lease) {
    token.check();
    take(key);
    if (_pending.length >= limit) take(_pending.keys.first);
    _pending[key] = (
      page: page,
      lease: lease,
      detach: token.listen(() => take(key)),
    );
  }

  bool get isEmpty => _pending.isEmpty;

  V? current(K key, BookDownloadLease lease) {
    final item = _pending[key];
    if (item == null || item.lease == lease) return item?.page;
    take(key);
    return null;
  }

  V? take(K key, [BookDownloadLease? lease]) {
    final item = _pending.remove(key);
    item?.detach();
    return item?.lease == lease ? item?.page : null;
  }

  void clear() {
    for (final entry in _pending.values) {
      entry.detach();
    }
    _pending.clear();
  }
}

extension BookCatalogVisibility on BooksRepository {
  Future<T> withNovelRequest<T>(
    CancellationToken token,
    Future<T> Function(CancellationToken active) action,
  ) => _withModuleRequest(BookKind.text, token, action);

  bool novelServiceAllowed(String host) =>
      kindAllowed(BookKind.text) &&
      sourceRisksReady &&
      !sourceRiskMutationPending &&
      !policy.supervision.enabled &&
      !policy.supervision.corrupted &&
      !quarantinedBookHost(host) &&
      !_sourceAccess.assessedQuarantined('', host) &&
      policy.textAllowed(host) &&
      !(policy.filterAdult &&
          (knownAdultHost(host) ||
              adultBookHost(host) ||
              _sourceAccess.assessedAdult('', host)));

  bool canOpenLegadoPage(BookSource source, Uri target, {bool login = false}) {
    if (closing ||
        source.kind != BookKind.text ||
        legadoUserPage(source.endpoint, source.endpoint, target.toString()) !=
            target ||
        !policy.textAllowed(target.toString()) ||
        !policy.textAllowed(Uri.decodeComponent(target.toString()))) {
      return false;
    }
    if (!login) {
      return source.legado?.asksBrowser == true &&
          _allowLegadoPage(source, target);
    }
    final current = _sourceAccess.entry(source.id);
    return current != null &&
        current.enabled &&
        (!source.needsScriptReview || current.rulesReviewed) &&
        target == source.legadoLoginPage &&
        sourceEntryAllowed(current) &&
        novelServiceAllowed(target.host) &&
        !_restrictedBookTarget(source, target, null) &&
        bookDownloadSourceFingerprint(source) ==
            bookDownloadSourceFingerprint(current.source);
  }

  /// Evaluates one catalog snapshot without opening chapter bodies.
  List<BookChapter> visibleCatalogChapters(
    Book book,
    Iterable<BookChapter> catalog,
  ) {
    if (!bookAllowed(book)) throw const ContentBlocked();
    return [
      for (final chapter in catalog)
        if (chapter.titlesAllowed(policy.textAllowed) &&
            _chapterTargetAllowed(book, chapter))
          chapter,
    ];
  }
}

extension _BookRepositoryRequestPolicy on BooksRepository {
  List<BookChapter> _visibleSavedCatalog(Book book, BookShelfEntry entry) {
    final saved = entry.chapters;
    final source = _sourceAccess.entry(book.sourceId)?.source;
    final pagination =
        source?.legado?.rules['nextContent'] ?? source?.rules['nextContent'];
    // Older shelf entries predate chapter boundary hints. Rebuild from the
    // complete order before hiding any chapter, without touching storage.
    final stopAtFirst =
        source?.legado != null &&
        source?.format == BookFormat.html &&
        entry.catalogOmitted == 0;
    final needBoundaries =
        book.kind == BookKind.text &&
        saved.length > 1 &&
        (pagination?.isNotEmpty == true ||
            source?.legado?.readsNavigation == true) &&
        (saved.first.nextChapterId == null ||
            stopAtFirst && saved.last.nextChapterId == null);
    final catalog = needBoundaries
        ? withChapterBoundaries(
            List.of(saved),
            stopAtFirst: stopAtFirst,
            onlyMissing: true,
          )
        : saved;
    final visible = visibleCatalogChapters(book, catalog);
    if (source != null && source.legado?.readsNavigation == true) {
      client.scriptMemory?.call(source, book)?.visible(book, visible);
    }
    return visible;
  }

  String? _catalogReparseRevision(Book book, BookShelfEntry? saved) {
    const current = 'yingsx-page-index-v1';
    final entry = _sourceAccess.entry(book.sourceId);
    if (saved == null ||
        saved.catalogRevision == current ||
        entry == null ||
        !entry.enabled ||
        !entry.source.builtin ||
        entry.source.endpoint.host != 'wap.yingsx.com' ||
        !entry.source.rules.containsKey('tocPageLinks')) {
      return null;
    }
    return current;
  }

  Future<void> _guardedAudioDownload(
    BookSource source,
    Book target,
    BookChapter targetChapter,
    Book origin,
    BookChapter originChapter,
    BookDownloadEvidence evidence,
    CancellationToken token,
    void Function() authorize,
    Future<void> Function() validate,
  ) => _withBookRequestGuard(source, origin, token, (active, guard) async {
    void requireCurrent() {
      active.check();
      authorize();
    }

    Future<void> validateCurrent() async {
      requireCurrent();
      await validate();
      requireCurrent();
    }

    await audioFiles.download(
      source,
      target,
      originChapter,
      active,
      requireCurrent,
      targetChapter: targetChapter,
      originBook: origin,
      evidence: evidence,
      requestGuard: guard,
      publish: (directory) => store.saveProvenAudio(
        target,
        targetChapter,
        directory,
        evidence,
        validateCurrent,
      ),
    );
    requireCurrent();
  }, invalidationIsBlocked: true);

  bool _canPassDetails(BookSource source, Book book) =>
      source.kind == BookKind.text &&
      source.format == BookFormat.html &&
      source.legado != null &&
      SourceCertificate.current == null &&
      Zone.current[_probeMemory] == null &&
      !store.vault.isPrivate(book.id) &&
      (!source.needsScriptReview ||
          _sourceAccess.entry(source.id)?.rulesReviewed == true);

  Future<Book> _guardedBookDetails(
    BookSource source,
    Book book,
    CancellationToken token,
    BookPolicyObservation observation,
  ) {
    _bookPages.detail.take(token);
    _bookPages.catalog.take(book);
    final revision = _discoveryRevision;
    final fingerprint = bookSourceCheckFingerprint(source);
    return _withBookRequestGuard(source, book, token, (active, guard) async {
      void authorizeObservation() {
        active.check();
        observation.check();
        final current = _sourceAccess.entry(source.id);
        if (_evidenceClosing ||
            _evidenceMutations != 0 ||
            !sourceRisksReady ||
            revision != _discoveryRevision ||
            current == null ||
            !current.enabled ||
            !sourceEntryAllowed(current) ||
            bookSourceCheckFingerprint(current.source) != fingerprint) {
          throw const RequestCancelled();
        }
      }

      final searchPage = _bookPages.search.take(book, downloadGuard.lease());
      final reuse = _canPassDetails(source, book);
      LegadoDetailPage? page;
      final result = await client.details(
        source,
        book,
        active,
        requestGuard: guard,
        searchPage: reuse ? searchPage : null,
        lookup: _bookLookup(source, book, active, guard),
        onLegadoPage: reuse ? (value) => page = value : null,
      );
      authorizeObservation();
      await _bookPolicy.rememberMetadata(
        book,
        result,
        bookAllowed: bookAllowed,
        authorize: authorizeObservation,
        afterCommit: afterBookPolicyCommitForTesting,
      );
      authorizeObservation();
      if (!_bookPolicy.metadataAllowed(result)) {
        throw const ContentBlocked();
      }
      if (!sourceAllowed(source) ||
          !bookAllowed(result) ||
          await _blocked(book.sourceId)) {
        throw const ContentBlocked();
      }
      authorizeObservation();
      if (page != null && _canPassDetails(source, result)) {
        _bookPages.detail.offer(token, token, page!, downloadGuard.lease());
      }
      return result;
    });
  }

  Future<List<BookChapter>> _guardedBookChapters(
    BookSource source,
    Book book,
    CancellationToken token, {
    bool resolveDownloads = false,
    required bool reuseDetail,
  }) => _withBookRequestGuard(source, book, token, (active, guard) async {
    _directText.remove(book.id);
    _bookPages.catalog.take(book);
    LegadoCatalogPages? catalog;
    final detailPage = _bookPages.detail.take(token, downloadGuard.lease());
    final lookup = _bookLookup(source, book, active, guard);
    final raw = await client.chapters(
      source,
      book,
      active,
      requestGuard: guard,
      lookup: lookup,
      onCatalogPages: _canPassDetails(source, book)
          ? (page) => catalog = page
          : null,
      detailPage:
          reuseDetail && detailPage != null && _canPassDetails(source, book)
          ? detailPage
          : null,
      resolveDownloads: resolveDownloads,
    );
    final chapters = visibleCatalogChapters(book, raw);
    if (chapters.length != raw.length) _directText.remove(book.id);
    active.check();
    if (!sourceAllowed(source) ||
        !bookAllowed(book) ||
        await _blocked(book.sourceId)) {
      throw const ContentBlocked();
    }
    active.check();
    if (source.legado?.readsNavigation == true) {
      client.scriptMemory?.call(source, book)?.visible(book, chapters);
    }
    if (lookup != null && chapters.isNotEmpty) {
      final located = lookup.confirmedLocation(book);
      _memoryFor(source).rememberLocation(book, located);
    }
    if (catalog != null &&
        chapters.length == raw.length &&
        _canPassDetails(source, book)) {
      _bookPages.catalog.offer(book, token, catalog!, downloadGuard.lease());
    }
    return chapters;
  });

  LegadoCatalogPages? _chapterPages(BookSource source, Book book) {
    final catalog = _bookPages.catalog;
    if (catalog.isEmpty) return null;
    final pages = catalog.current(book, downloadGuard.lease());
    return pages != null && _canPassDetails(source, book) ? pages : null;
  }

  Iterable<LegadoCategory> _restrictedCategories(BookSource source) => [
    ...?source.legado?.categories,
    ...source.discoveryCategories,
  ].where((category) => !bookCategoryAllowed(policy, category));

  bool _restrictedBookTarget(BookSource source, Uri uri, String? reference) =>
      policy.filterAdult &&
      bookDiscoveryStaticTargetDenied(
        source,
        uri,
        reference,
        _restrictedCategories(source),
      );

  LegadoSourceMemory _memoryFor(BookSource source) {
    final memory = Zone.current[_probeMemory] as LegadoMemory? ?? _scriptMemory;
    return memory.forSource(source, (
      _sourceAccess.generation,
      _bookPolicy.generation,
    ));
  }

  LegadoSourceMemory? _legadoMemory(BookSource source, Book? book) {
    if (!_allowLegadoPage(source, source.endpoint) ||
        book != null && store.vault.isPrivate(book.id)) {
      return null;
    }
    return _memoryFor(source);
  }

  bool Function() _sitePermission(
    BookSource source,
    Book? book,
    BookSiteOption option,
  ) {
    final stamp = _sourceAccess.generation;
    final policyStamp = _bookPolicy.generation;
    final configuration = sourceConfigurationRevision;
    bool current() {
      final entry = _sourceAccess.entry(source.id);
      return entry != null &&
          option.granted(entry) &&
          entry.enabled &&
          (!source.needsScriptReview || entry.rulesReviewed) &&
          option.supported(source) &&
          !closing &&
          _sourceAccess.ready &&
          !sourceConfigurationChanging &&
          configuration == sourceConfigurationRevision &&
          stamp == _sourceAccess.generation &&
          policyStamp == _bookPolicy.generation &&
          SourceCertificate.current == null &&
          !policy.supervision.enabled &&
          !policy.supervision.corrupted &&
          (book == null || !store.vault.isPrivate(book.id)) &&
          novelServiceAllowed(source.endpoint.host) &&
          sourceEntryAllowed(entry) &&
          bookDownloadSourceFingerprint(entry.source) ==
              bookDownloadSourceFingerprint(source);
    }

    return current;
  }

  bool Function(Uri)? _readingQueryApproval(BookSource source, Book? book) {
    final current = _sitePermission(
      source,
      book,
      BookSiteOption.readingQueries,
    );
    if (!current()) return null;
    return (uri) =>
        current() &&
        uri.origin == source.endpoint.origin &&
        !_restrictedBookTarget(source, uri, null);
  }

  LegadoCookieRequest? _legadoCookies(BookSource source, Book? book) {
    final current = _sitePermission(source, book, BookSiteOption.cookies);
    if (!current()) return null;
    return _memoryFor(source).cookies(source.endpoint).request(current);
  }

  bool _allowLegadoPage(BookSource source, Uri uri) {
    final current = _sourceAccess.entry(source.id);
    if ((!source.hasLegadoWeb && !source.hasLegadoHelpers) ||
        current == null ||
        closing ||
        !novelServiceAllowed(uri.host) ||
        !sourceEntryAllowed(current) ||
        uri.origin != source.endpoint.origin ||
        _restrictedBookTarget(source, uri, null)) {
      return false;
    }
    final stamp = bookDownloadSourceFingerprint(source);
    if (stamp != bookDownloadSourceFingerprint(current.source)) return false;
    return current.enabled && current.rulesReviewed ||
        Zone.current[_legadoPageProbe] == stamp;
  }

  bool _chapterTargetAllowed(Book book, BookChapter chapter) {
    final source =
        _sourceAccess.entry(book.sourceId)?.source ??
        _verifiedSources[book.sourceId];
    return source == null ||
        !_restrictedBookTarget(source, chapter.uri, chapter.request);
  }

  Future<T> _withBookRequestGuard<T>(
    BookSource source,
    Book book,
    CancellationToken cancellation,
    Future<T> Function(CancellationToken token, BookRequestGuard? guard)
    action, {
    bool allowDisabled = false,
    bool invalidationIsBlocked = false,
  }) async {
    if (source.format != BookFormat.html &&
        source.kind != BookKind.comic &&
        !source.isLegadoTextFeed) {
      return _withModuleRequest(
        source.kind,
        cancellation,
        (active) => action(active, null),
      );
    }
    final lease = _DiscoveryLease(
      this,
      source,
      cancellation,
      allowDisabled: allowDisabled,
    );
    void check() {
      lease.check();
      if (!bookAllowed(book)) throw const ContentBlocked();
    }

    void requestGuard(Uri uri, String? reference) {
      check();
      if (_restrictedBookTarget(source, uri, reference)) {
        throw const ContentBlocked('该地址属于受限分类');
      }
    }

    try {
      check();
      final result = await action(lease.token, requestGuard);
      check();
      return result;
    } catch (_) {
      // Explicit caller cancellation remains cancellation. For downloads a
      // revoked source/policy lease must stop fallback as a content block.
      cancellation.check();
      if (_evidenceClosing) throw const RequestCancelled();
      try {
        check();
      } on RequestCancelled {
        if (invalidationIsBlocked) {
          throw const ContentBlocked('内容策略或来源已变化');
        }
        rethrow;
      }
      rethrow;
    } finally {
      lease.dispose();
    }
  }

  Future<T> _withModuleRequest<T>(
    BookKind kind,
    CancellationToken cancellation,
    Future<T> Function(CancellationToken) action,
  ) async {
    cancellation.check();
    if (closing) throw const RequestCancelled();
    if (!_activeKinds.contains(kind)) {
      throw const ContentBlocked('该阅读模块已停用');
    }
    final active = CancellationToken();
    final unlink = cancellation.listen(active.cancel);
    _moduleTokens[active] = kind;
    try {
      final result = await action(active);
      active.check();
      return result;
    } finally {
      unlink();
      _moduleTokens.remove(active);
    }
  }
}

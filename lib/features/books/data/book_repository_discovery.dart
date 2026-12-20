part of 'books_repository.dart';

typedef BookSearchUpdate = ({
  String? sourceId,
  List<Book> books,
  int completed,
  int total,
  bool failed,
  bool certificateFailed,
  int? latencyMs,
});

Uri? _bookAddress(String query) {
  final uri = Uri.tryParse(query);
  if (uri == null ||
      !uri.hasAuthority ||
      !const {'http', 'https'}.contains(uri.scheme)) {
    return null;
  }
  return legacyBookUri(uri);
}

final _searchFingerprints = Expando<String>();
String _searchFingerprint(BookSource source) =>
    _searchFingerprints[source] ??= jsonEncode(source.toJson());

extension LegadoExploreSelection on BooksRepository {
  List<LegadoExploreChoice> exploreChoices(BookSource source) {
    if (source.kind != BookKind.text ||
        source.legado?.usesExploreChoices != true) {
      return const [];
    }
    final state = client.scriptMemory?.call(source, null);
    if (state == null) return const [];
    bool allowed(String label) =>
        policy.textAllowed(label) &&
        bookCategoryAllowed(policy, LegadoCategory(label, '/'));
    final result = <LegadoExploreChoice>[];
    for (final choice in state.choices) {
      if (!allowed(choice.title)) continue;
      final values = choice.values.where(allowed).toList();
      if (values.isEmpty) continue;
      result.add(
        LegadoExploreChoice(
          choice.title,
          List.unmodifiable(values),
          values.contains(choice.selected) ? choice.selected : '',
        ),
      );
    }
    return result;
  }

  Future<void> selectExploreChoice(
    BookSource source,
    String title,
    String value,
    CancellationToken token,
  ) async {
    final lease = _DiscoveryLease(this, source, token);
    try {
      lease.check();
      final state = client.scriptMemory?.call(source, null);
      void check() {
        lease.check();
        if (state == null ||
            !identical(state, client.scriptMemory?.call(source, null)) ||
            !exploreChoices(source).any(
              (choice) =>
                  choice.title == title && choice.values.contains(value),
            )) {
          throw const ContentBlocked('该筛选选项已不可用');
        }
      }

      check();
      await state!.choose(title, value, check);
      _discoveryCursors.removeWhere(
        (_, cursor) => cursor.sourceId == source.id,
      );
    } finally {
      lease.dispose();
    }
  }
}

/// Discovery always selects from the current, policy-filtered categories.
extension AggregateBookDiscovery on BooksRepository {
  /// Continue the first allowed category through the same guarded cursor
  /// path as a selected channel, with aggregate certificate consent only.
  Future<BookDiscoveryPage> aggregateDiscoveryPage(
    BookSourceEntry entry,
    CancellationToken token, {
    required int page,
    String? cursor,
  }) async {
    final source = entry.source;
    await ensureSourceRiskLoaded();
    token.check();
    if (source.kind != BookKind.text ||
        !source.hasDiscovery ||
        !entry.enabled ||
        !_currentSearchEntry(entry)) {
      throw const ContentBlocked();
    }
    final certificate =
        certificateExceptionsAvailable &&
            allowAggregateCertificateExceptions?.call() == true
        ? _aggregateCertificate(source, await _certificatePins())
        : null;
    Future<BookDiscoveryPage> fetch() => _discoverPage(
      source.kind,
      source.id,
      token,
      page: page,
      cursor: cursor,
    );
    final result = await (certificate?.run(fetch) ?? fetch());
    token.check();
    if (!_currentSearchEntry(entry)) throw const ContentBlocked();
    return result;
  }
}

extension _BookRepositoryDiscovery on BooksRepository {
  Future<({List<Book> books, int failed})> _find(
    BookKind kind,
    String query,
    CancellationToken token, {
    String? sourceId,
    LegadoCategory? category,
    int page = 1,
    int? maxSources,
    Map<String, int> searchPages = const {},
    Set<String>? sourceIds,
    String? preferredSource,
    String? excludedSource,
    bool skipQidian = false,
    bool favorites = false,
    BookSearchField field = BookSearchField.all,
    List<BookSourceEntry>? availableSources,
    void Function(BookSearchUpdate)? onProgress,
    void Function(String, Exception)? onSourceFailure,
    Map<String, SourceCertificateFailure> temporaryCertificates = const {},
  }) async {
    await ensureSourceRiskLoaded();
    if (!kindAllowed(kind)) throw const ContentBlocked();
    if (query.isNotEmpty && !policy.textAllowed(query)) {
      throw const ContentBlocked();
    }
    final address = _bookAddress(query);
    final entries = (availableSources ?? await sources(kind, enabledOnly: true))
        .where((entry) {
          if (!entry.enabled ||
              !comicAccess.allowed(entry.source) ||
              entry.source.kind != kind ||
              !_currentSearchEntry(entry) ||
              (skipQidian && isQidianHost(entry.source.endpoint.host)) ||
              entry.source.id == excludedSource ||
              (sourceId != null && sourceId != entry.source.id) ||
              (sourceIds != null && !sourceIds.contains(entry.source.id))) {
            return false;
          }
          if (address != null) return entry.source.acceptsBookAddress(address);
          return entry.source.hasDiscovery ||
              (query.isNotEmpty && entry.source.hasSearch);
        })
        .toList();
    final prioritized = _prioritize(entries, preferredSource, favorites);
    if (sourceId == null && query.isEmpty && kind == BookKind.audio) {
      final index = prioritized.indexWhere(
        (entry) => entry.source.format == BookFormat.bookan,
      );
      if (index > 0) prioritized.insert(0, prioritized.removeAt(index));
    }
    final selected = maxSources == null
        ? prioritized
        : prioritized.take(maxSources).toList();
    token.check();
    onProgress?.call((
      sourceId: null,
      books: [],
      completed: 0,
      total: selected.length,
      failed: false,
      certificateFailed: false,
      latencyMs: null,
    ));
    return _searchSources(
      kind,
      selected,
      query,
      token,
      category,
      page,
      address,
      field,
      onProgress,
      searchPages: searchPages,
      onSourceFailure: onSourceFailure,
      temporaryCertificates: temporaryCertificates,
      certificatePins:
          sourceId == null &&
              certificateExceptionsAvailable &&
              allowAggregateCertificateExceptions?.call() == true
          ? await _certificatePins()
          : const {},
    );
  }

  Future<Set<String>> _refreshShelfEntries(
    Iterable<BookShelfEntry> entries,
    CancellationToken token, {
    required bool followedOnly,
  }) async {
    token.check();
    await ensureSourceRiskLoaded();
    BookCatalogCapacityExceeded? capacityError;
    final failed = <String>{};
    for (final entry in entries) {
      token.check();
      final book = entry.book;
      if (followedOnly && !entry.following) continue;
      if (book.sourceId == 'local' || !bookAllowed(book)) continue;
      try {
        final fresh = await chapters(book, token, refresh: true);
        token.check();
        if (!bookAllowed(book)) continue;
        if (fresh.isEmpty) {
          failed.add(book.id);
          continue;
        }
        await store.updateShelfChapters(
          book,
          fresh,
          followedOnly: followedOnly,
        );
      } on BookCatalogCapacityExceeded catch (error) {
        capacityError = error;
      } on Exception {
        token.check();
        if (bookAllowed(book)) failed.add(book.id);
      }
    }
    token.check();
    if (capacityError != null) throw capacityError;
    return failed;
  }

  List<BookSourceEntry> _prioritize(
    Iterable<BookSourceEntry> entries,
    String? preferredSource,
    bool favorites,
  ) => [
    ...entries.where(
      (entry) =>
          entry.source.id == preferredSource && (!favorites || entry.favorite),
    ),
    ...entries.where(
      (entry) => entry.source.id != preferredSource && entry.favorite,
    ),
    if (!favorites)
      ...entries.where(
        (entry) => entry.source.id != preferredSource && !entry.favorite,
      ),
  ];

  bool _currentSearchEntry(BookSourceEntry snapshot) {
    final current = _sourceAccess.entry(snapshot.source.id);
    if (current == null || !current.enabled || !sourceEntryAllowed(current)) {
      return false;
    }
    return identical(current.source, snapshot.source) ||
        _searchFingerprint(current.source) ==
            _searchFingerprint(snapshot.source);
  }

  Future<({List<Book> books, int failed})> _searchSources(
    BookKind kind,
    List<BookSourceEntry> selected,
    String query,
    CancellationToken token,
    LegadoCategory? category,
    int page,
    Uri? address,
    BookSearchField field,
    void Function(BookSearchUpdate)? onProgress, {
    required Map<String, int> searchPages,
    required Map<String, List<String>> certificatePins,
    required Map<String, SourceCertificateFailure> temporaryCertificates,
    void Function(String, Exception)? onSourceFailure,
  }) async {
    final results = <String, List<Book>>{};
    final match = address == null && query.trim().isNotEmpty
        ? BookSearchQuery(query, field)
        : null;
    final interactive = query.isNotEmpty && category == null && address == null;
    var failed = 0;
    var cursor = 0, completed = 0;
    Future<void> fetchSources() async {
      while (cursor < selected.length) {
        token.check();
        final entry = selected[cursor++];
        final source = entry.source;
        var books = <Book>[];
        var failure = false;
        var certificateFailed = false;
        int? latencyMs;
        try {
          if (_currentSearchEntry(entry) &&
              !await _blocked(source.id) &&
              _currentSearchEntry(entry)) {
            final watch = Stopwatch()..start();
            Future<List<Book>> search() => _searchEntry(
              source,
              query,
              token,
              category,
              interactive ? searchPages[source.id] ?? page : page,
              address,
              interactive,
              field,
            );
            final certificate = _aggregateCertificate(source, certificatePins);
            final temporary = temporaryCertificates[source.id];
            final found = await (temporary != null
                ? withTemporarySourceCertificate(source.id, temporary, search)
                : certificate == null
                ? search()
                : certificate.run(search));
            latencyMs = watch.elapsedMilliseconds;
            if (_currentSearchEntry(entry) &&
                !await _blocked(source.id) &&
                _currentSearchEntry(entry)) {
              final allowEpisodeMatches =
                  (source.kind == BookKind.audio || source.isLegadoTextFeed) &&
                  source.format == BookFormat.feed &&
                  field == BookSearchField.all;
              books = found
                  .where(
                    (book) =>
                        bookAllowed(book) &&
                        (match == null ||
                            allowEpisodeMatches ||
                            match.rank(book) != null),
                  )
                  .toList();
            }
          }
        } on Exception catch (error) {
          failed++;
          failure = true;
          certificateFailed = error is SourceCertificateFailure;
          if (!token.isCancelled) onSourceFailure?.call(source.id, error);
        }
        token.check();
        if (books.isNotEmpty) results[source.id] = books;
        onProgress?.call((
          sourceId: source.id,
          books: books,
          completed: ++completed,
          total: selected.length,
          failed: failure,
          certificateFailed: certificateFailed,
          latencyMs: latencyMs,
        ));
      }
    }

    final operation = interactive
        ? BookOperation.search
        : BookOperation.discovery;
    final workers = parallelism[operation.forKind(kind)];
    await Future.wait(
      List.generate(math.min(workers, selected.length), (_) => fetchSources()),
    );
    token.check();
    return (
      books: selected
          .expand((entry) => results[entry.source.id] ?? const <Book>[])
          .where(bookAllowed)
          .toList(),
      failed: failed,
    );
  }

  Future<List<Book>> _searchEntry(
    BookSource source,
    String query,
    CancellationToken parent,
    LegadoCategory? category,
    int page,
    Uri? address,
    bool interactive,
    BookSearchField field,
  ) async {
    final request = CancellationToken();
    final unlink = parent.listen(request.cancel);
    final deadline = interactive
        ? Timer(const Duration(seconds: 12), request.cancel)
        : null;
    try {
      final revision = _discoveryRevision;
      final lease = downloadGuard.lease();
      ({Book book, LegadoDetailPage page})? fromSearch;
      final found = await _booksWithDiscoveryPolicy(
        source,
        query,
        request,
        category: category,
        page: page,
        bookAddress: address,
        field: field,
        onSearchPage: (book, page) => fromSearch = (book: book, page: page),
      );
      request.check();
      if (fromSearch case final hit?) {
        final book = hit.book;
        if (revision == _discoveryRevision &&
            lease == downloadGuard.lease() &&
            found.any((item) => identical(item, book)) &&
            _canPassDetails(source, book) &&
            bookAllowed(book)) {
          _bookPages.search.offer(book, parent, hit.page, lease);
        }
      }
      return found;
    } on RequestCancelled {
      if (!parent.isCancelled && deadline != null && !deadline.isActive) {
        throw const RemoteFailure(FailureKind.timeout, '搜索超时');
      }
      rethrow;
    } finally {
      deadline?.cancel();
      unlink();
    }
  }

  Future<List<LegadoCategory>> _discoveryCategories(
    BookKind kind,
    String sourceId,
    CancellationToken cancellation,
  ) async {
    final source = await _enabledSource(kind, sourceId);
    final lease = _DiscoveryLease(this, source, cancellation);
    try {
      final selection = await _discoverySelection(source, null, lease);
      lease.check();
      return selection.allowed;
    } finally {
      lease.dispose();
    }
  }

  Future<BookDiscoveryPage> _discoverPage(
    BookKind kind,
    String sourceId,
    CancellationToken cancellation, {
    LegadoCategory? category,
    int page = 1,
    String? cursor,
  }) async {
    final source = await _enabledSource(kind, sourceId);
    final lease = _DiscoveryLease(this, source, cancellation);
    try {
      final issued = cursor == null ? null : _discoveryCursors[cursor];
      if (cursor != null &&
          (issued == null ||
              issued.sourceId != source.id ||
              issued.fingerprint != lease.fingerprint ||
              issued.page != page)) {
        throw const ContentBlocked('分类或分页已失效，请刷新');
      }
      final selection = await _discoverySelection(source, category, lease);
      lease.check();
      if (selection.empty) {
        if (cursor != null) throw const ContentBlocked('分类或分页已失效');
        return (books: <Book>[], next: null);
      }
      if (cursor == null &&
          policy.filterAdult &&
          !bookDiscoveryPageAllowed(
            source,
            selection.selected,
            selection.denied,
            page,
          )) {
        throw const ContentBlocked('该分页无法验证分类范围');
      }
      final scope = _discoveryScope(source, selection.selected, lease.revision);
      final actualCursor = cursor == null
          ? null
          : issued?.matching(scope, page);
      if (cursor != null && actualCursor == null) {
        throw const ContentBlocked('分类或分页已失效，请刷新');
      }
      if (actualCursor != null &&
          policy.filterAdult &&
          !bookDiscoveryNextAllowed(
            source,
            selection.selected,
            selection.denied,
            actualCursor,
            page,
          )) {
        throw const ContentBlocked('该分页无法验证分类范围');
      }
      // Each cursor owns the bindings used to generate its URL. Copy on
      // read so parallel requests or a failed retry cannot change the cursor.
      final variables = <String, String>{...?issued?.variables};
      final result = await client.discover(
        source,
        lease.token,
        legadoPageVariables: variables,
        category: selection.selected,
        page: page,
        cursor: actualCursor,
        allowDiscoveryNetworkExpansion: !policy.filterAdult,
      );
      lease.check();
      final next = result.next;
      final permitted =
          next != null &&
          (!policy.filterAdult ||
              bookDiscoveryNextAllowed(
                source,
                selection.selected,
                selection.denied,
                next,
                page + 1,
              ));
      return (
        books: result.books.where(bookAllowed).toList(),
        next: permitted
            ? _rememberDiscoveryCursor(source, scope, page + 1, next, variables)
            : null,
      );
    } finally {
      lease.dispose();
    }
  }

  Future<List<Book>> _booksWithDiscoveryPolicy(
    BookSource source,
    String query,
    CancellationToken cancellation, {
    LegadoCategory? category,
    int page = 1,
    Uri? bookAddress,
    bool allowDisabled = false,
    BookSourceEntry? reviewedSearch,
    LegadoPageSink? onSearchPage,
    BookSearchField field = BookSearchField.all,
  }) async {
    final isDiscovery =
        bookAddress == null &&
        (query.isEmpty ||
            source.isLegadoTextFeed ||
            (source.format == BookFormat.html &&
                source.legado != null &&
                source.legado!.search.isEmpty));
    // A plain search form gets no script permissions. Only the explicitly
    // selected source revision may follow a public result once.
    final revision = _discoveryRevision;
    bool allowResult(Uri uri) {
      final entry = _sourceAccess.entry(source.id);
      return entry != null &&
          entry.enabled &&
          entry.searchRedirect &&
          (!source.needsScriptReview || entry.rulesReviewed) &&
          !cancellation.isCancelled &&
          revision == _discoveryRevision &&
          _evidenceMutations == 0 &&
          sourceRisksReady &&
          !closing &&
          !policy.supervision.enabled &&
          !policy.supervision.corrupted &&
          SourceCertificate.current == null &&
          uri.origin == source.endpoint.origin &&
          sourceEntryAllowed(entry) &&
          novelServiceAllowed(uri.host) &&
          !_restrictedBookTarget(source, uri, null) &&
          bookDownloadSourceFingerprint(source) ==
              bookDownloadSourceFingerprint(entry.source);
    }

    final redirect =
        !isDiscovery &&
            category == null &&
            bookAddress == null &&
            source.supportsLegadoSearchRedirect &&
            allowResult(source.endpoint)
        ? allowResult
        : null;
    if (!isDiscovery &&
        bookAddress == null &&
        category == null &&
        source.needsSearchReview) {
      final lease = _DiscoveryLease(
        this,
        source,
        cancellation,
        allowDisabled: allowDisabled,
      );
      void authorize(BookSource target) {
        lease.check();
        final current = _sourceAccess.entry(source.id);
        final oneShot =
            allowDisabled &&
            reviewedSearch != null &&
            reviewedSearch.source.id == source.id &&
            bookSourceCheckFingerprint(reviewedSearch.source) ==
                lease.fingerprint;
        if (current == null ||
            !(oneShot || current.enabled && current.searchReviewed) ||
            !sourceAllowed(target) ||
            (target.endpoint.host != source.endpoint.host &&
                !novelServiceAllowed(target.endpoint.host)) ||
            !policy.textAllowed(target.endpoint.host)) {
          throw const ContentBlocked('请在书源管理中重新确认本次搜索使用的站点与提交方式');
        }
      }

      try {
        lease.check();
        final found = await client.books(
          source,
          query,
          lease.token,
          onSearchPage: onSearchPage,
          allowSearchResult: redirect,
          page: page,
          authorizeScriptSearch: authorize,
        );
        lease.check();
        return found;
      } finally {
        lease.dispose();
      }
    }
    if (!isDiscovery &&
        category == null &&
        (bookAddress == null || !policy.filterAdult)) {
      return client.books(
        source,
        query,
        cancellation,
        onSearchPage: onSearchPage,
        allowSearchResult: redirect,
        page: page,
        bookAddress: bookAddress,
      );
    }
    final lease = _DiscoveryLease(
      this,
      source,
      cancellation,
      allowDisabled: allowDisabled,
    );
    try {
      final selection = await _discoverySelection(source, category, lease);
      lease.check();
      if (bookAddress != null &&
          bookDiscoveryCategoryDenied(
            source,
            LegadoCategory('', bookAddress.toString()),
            selection.denied,
          )) {
        throw const ContentBlocked('该地址可能属于受限分类');
      }
      if (bookAddress != null) {
        final result = await client.books(
          source,
          query,
          lease.token,
          onSearchPage: onSearchPage,
          bookAddress: bookAddress,
          allowDiscoveryNetworkExpansion: !policy.filterAdult,
        );
        lease.check();
        return result.where(bookAllowed).toList();
      }
      if (selection.empty) return [];
      if (isDiscovery &&
          policy.filterAdult &&
          !bookDiscoveryPageAllowed(
            source,
            selection.selected,
            selection.denied,
            page,
          )) {
        throw const ContentBlocked('该分页无法验证分类范围');
      }
      final List<Book> result;
      if (source.isLegadoTextFeed && query.isNotEmpty) {
        result = await _feedMatches(
          source,
          query,
          lease,
          selection.selected,
          field,
        );
      } else if (query.isEmpty && bookAddress == null) {
        result = (await client.discover(
          source,
          lease.token,
          category: selection.selected,
          page: page,
          allowDiscoveryNetworkExpansion: !policy.filterAdult,
        )).books;
      } else {
        result = await client.books(
          source,
          query,
          lease.token,
          onSearchPage: onSearchPage,
          category: selection.selected,
          page: page,
          bookAddress: bookAddress,
          allowDiscoveryNetworkExpansion: !policy.filterAdult,
        );
      }
      lease.check();
      return result.where(bookAllowed).toList();
    } finally {
      lease.dispose();
    }
  }

  Future<List<Book>> _feedMatches(
    BookSource source,
    String query,
    _DiscoveryLease lease,
    LegadoCategory? category,
    BookSearchField field,
  ) async {
    final feeds = await client.books(
      source,
      '',
      lease.token,
      category: category,
      allowDiscoveryNetworkExpansion: !policy.filterAdult,
    );
    lease.check();
    if (field != BookSearchField.all) return feeds;
    final match = BookSearchQuery(query, field);
    final term = bookIdentity(query);
    final result = <Book>[];
    for (final feed in feeds.where(bookAllowed)) {
      if (match.rank(feed) != null) {
        result.add(feed);
        continue;
      }
      if (term.isEmpty) continue;
      final articles = await _withBookRequestGuard(
        source,
        feed,
        lease.token,
        (active, guard) =>
            client.chapters(source, feed, active, requestGuard: guard),
        allowDisabled: lease.allowDisabled,
      );
      lease.check();
      final item = visibleCatalogChapters(
        feed,
        articles,
      ).where((c) => bookIdentity(c.title).contains(term)).firstOrNull;
      if (item != null) {
        result.add(
          feed.withDetails(
            Book(
              source.id,
              source.kind,
              feed.title,
              '',
              feed.uri,
              latestChapter: item.title,
              updatedLabel: item.updatedLabel,
            ),
          ),
        );
      }
    }
    return result;
  }

  Future<_DiscoverySelection> _discoverySelection(
    BookSource source,
    LegadoCategory? requested,
    _DiscoveryLease lease,
  ) async {
    lease.check();
    final denied = <LegadoCategory>[];
    final categories = await client.categories(
      source,
      lease.token,
      allowCategory: (category) => bookCategoryAllowed(policy, category),
      onDenied: denied.add,
      allowDiscoveryNetworkExpansion: !policy.filterAdult,
    );
    lease.check();
    denied.addAll(
      categories.where((category) => !bookCategoryAllowed(policy, category)),
    );
    final allowed = [
      for (final category in categories)
        if (bookCategoryAllowed(policy, category) &&
            !(policy.filterAdult &&
                denied.isNotEmpty &&
                _globalDiscoveryCategory(source, category)) &&
            !bookDiscoveryCategoryDenied(source, category, denied))
          category,
    ];
    LegadoCategory? selected;
    if (requested != null) {
      selected = allowed
          .where((item) => _sameCategory(item, requested))
          .firstOrNull;
      if (selected == null) throw const ContentBlocked('该分类已不可用');
    } else {
      selected = allowed.firstOrNull;
    }
    // A null category is only a default for genuinely category-less sources.
    // Legado otherwise asks its client for the unfiltered list a second time.
    final empty =
        categories.isNotEmpty && allowed.isEmpty ||
        (categories.isEmpty &&
            (source.format == BookFormat.html ||
                source.isLegadoTextFeed &&
                    source.legado!.categories.isNotEmpty) &&
            source.legado != null);
    return _DiscoverySelection(allowed, selected, empty, denied);
  }

  void _discoveryPolicyChanged() {
    final snapshot = bookSitePolicySnapshot(policy);
    if (snapshot == _discoveryPolicySnapshot) return;
    _discoveryPolicySnapshot = snapshot;
    _scriptMemory.clear();
    _invalidateDiscovery();
  }

  void _discoveryRiskChanged() => _invalidateDiscovery();

  void _invalidateDiscovery() {
    _discoveryRevision++;
    _discoveryCursors.clear();
    _bookPages.clear();
    for (final token in _discoveryTokens.keys.toList()) {
      token.cancel();
    }
  }

  String _rememberDiscoveryCursor(
    BookSource source,
    String scope,
    int page,
    String cursor,
    Map<String, String> bindings,
  ) {
    final variables = legadoVariables(bindings);
    final key = sha256
        .convert(utf8.encode(jsonEncode([scope, page, cursor, variables])))
        .toString();
    if (!_discoveryCursors.containsKey(key) &&
        _discoveryCursors.length >= 128) {
      _discoveryCursors.remove(_discoveryCursors.keys.first);
    }
    _discoveryCursors[key] = _DiscoveryCursor(
      source.kind,
      source.id,
      bookSourceCheckFingerprint(source),
      scope,
      page,
      cursor,
      variables,
    );
    return key;
  }
}

bool _globalDiscoveryCategory(BookSource source, LegadoCategory category) {
  if (source.format == BookFormat.ximalaya &&
      category.address == XimalayaAudioClient.featuredCategory.address) {
    return true;
  }
  if (source.format == BookFormat.shuyin && category.address == '0') {
    return true;
  }
  return const {
    '全部',
    '所有',
    '聚合',
    '全部分类',
    '所有分类',
    '全部作品',
    '所有作品',
  }.contains(category.title.trim());
}

bool _sameCategory(LegadoCategory a, LegadoCategory b) =>
    a.title == b.title && a.group == b.group && a.address == b.address;

String _discoveryScope(
  BookSource source,
  LegadoCategory? category,
  int revision,
) => jsonEncode([
  source.id,
  bookSourceCheckFingerprint(source),
  category?.title,
  category?.group,
  category?.address,
  revision,
]);

final class _DiscoverySelection {
  const _DiscoverySelection(
    this.allowed,
    this.selected,
    this.empty,
    this.denied,
  );
  final List<LegadoCategory> allowed;
  final List<LegadoCategory> denied;
  final LegadoCategory? selected;
  final bool empty;
}

final class _DiscoveryCursor {
  const _DiscoveryCursor(
    this.kind,
    this.sourceId,
    this.fingerprint,
    this.scope,
    this.page,
    this.cursor,
    this.variables,
  );
  final Map<String, String> variables;
  final BookKind kind;
  final String sourceId, fingerprint, scope, cursor;
  final int page;
  String? matching(String expected, int expectedPage) =>
      scope == expected && page == expectedPage ? cursor : null;
}

final class _DiscoveryLease {
  _DiscoveryLease(
    this.books,
    this.source,
    CancellationToken cancellation, {
    this.allowDisabled = false,
  }) : revision = books._discoveryRevision,
       fingerprint = bookSourceCheckFingerprint(source) {
    _unlink = cancellation.listen(token.cancel);
    books._discoveryTokens[token] = source.kind;
  }

  final BooksRepository books;
  final BookSource source;
  final bool allowDisabled;
  final int revision;
  final String fingerprint;
  final token = CancellationToken();
  late final void Function() _unlink;

  void check() {
    token.check();
    final current = books._sourceAccess.entry(source.id);
    if (books._evidenceClosing ||
        books._evidenceMutations != 0 ||
        !books.sourceRisksReady ||
        revision != books._discoveryRevision ||
        !books.sourceAllowed(source) ||
        (current == null && !allowDisabled) ||
        (current != null &&
            ((!allowDisabled && !current.enabled) ||
                !books.sourceEntryAllowed(current) ||
                bookSourceCheckFingerprint(current.source) != fingerprint))) {
      throw const RequestCancelled();
    }
  }

  void dispose() {
    _unlink();
    books._discoveryTokens.remove(token);
  }
}

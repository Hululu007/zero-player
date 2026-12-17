part of 'books_repository.dart';

// A one-off probe uses its own async scope. It must not authorize a
// simultaneous download or persist permission for an imported replacement.
final _legadoPageProbe = Object();
final _probeMemory = Object();

extension _BookRepositoryProbe on BooksRepository {
  Future<void> _probe(
    BookSource source,
    String query,
    CancellationToken cancellation, {
    BookSourceEntry? reviewedSearch,
  }) {
    Future<void> run() =>
        _probeSource(source, query, cancellation, reviewedSearch);
    if ((!source.hasLegadoWeb && !source.hasLegadoHelpers) ||
        reviewedSearch == null ||
        reviewedSearch.source.id != source.id) {
      return run();
    }
    return runZoned(
      run,
      zoneValues: {
        _legadoPageProbe: bookDownloadSourceFingerprint(reviewedSearch.source),
        _probeMemory: LegadoMemory(),
      },
    );
  }

  Future<void> _probeSource(
    BookSource source,
    String query,
    CancellationToken cancellation,
    BookSourceEntry? reviewedSearch,
  ) async {
    policy.supervision.require(SensitiveOperation.channels);
    await ensureSourceRiskLoaded();
    if (!sourceAllowed(source) ||
        !comicAccess.allowed(source) ||
        await _blocked(source.id)) {
      throw const ContentBlocked();
    }
    final lease = _DiscoveryLease(
      this,
      source,
      cancellation,
      allowDisabled: true,
    );
    final token = lease.token;
    BookPolicyObservation? observation;
    try {
      lease.check();
      final watch = Stopwatch()..start();
      var status = '';
      var stage = '搜索';
      try {
        LegadoDetailPage? searchPage;
        final books = await _booksWithDiscoveryPolicy(
          source,
          query,
          token,
          bookAddress: _bookAddress(query),
          reviewedSearch: reviewedSearch,
          onSearchPage: (book, page) => searchPage = page,
          allowDisabled: true,
        );
        final book = books.where(bookAllowed).firstOrNull;
        if (book == null) throw const FormatException('没有匹配作品，试试该源中已知的书名');
        final activeObservation = _bookPolicy.startObservation(book.id);
        observation = activeObservation;
        void authorizeObservation() {
          lease.check();
          activeObservation.check();
        }

        stage = '详情';
        LegadoDetailPage? probePage;
        final details = await _probeDetails(
          source,
          book,
          token,
          authorizeObservation,
          searchPage,
          (page) => probePage = page,
        );
        if (!bookAllowed(details)) throw const ContentBlocked();
        stage = '目录';
        LegadoCatalogPages? catalog;
        final chapters = await _withBookRequestGuard(
          source,
          details,
          token,
          (active, guard) => client.chapters(
            source,
            details,
            active,
            requestGuard: guard,
            detailPage: store.vault.isPrivate(details.id) ? null : probePage,
            onCatalogPages:
                SourceCertificate.current == null &&
                    !store.vault.isPrivate(details.id)
                ? (page) => catalog = page
                : null,
          ),
          allowDisabled: true,
        );
        authorizeObservation();
        final chapter = chapters
            .where(
              (c) =>
                  c.titlesAllowed(policy.textAllowed) &&
                  _chapterTargetAllowed(details, c),
            )
            .firstOrNull;
        if (chapter == null) throw const FormatException('目录没有可用章节');
        stage = source.kind == BookKind.text
            ? '正文'
            : source.kind == BookKind.comic
            ? '图片'
            : '音频';
        await _probeChapter(source, book, details, chapter, token, catalog);
        authorizeObservation();
        status = '可用 · ${watch.elapsedMilliseconds} ms';
      } on RequestCancelled {
        rethrow;
      } on FormatException catch (error) {
        status = '$stage · ${error.message}';
      } on RemoteFailure catch (error) {
        status = '$stage · ${error.message}';
      } on Exception {
        status = '$stage · 检测失败';
      }
      lease.check();
      await _saveSource(source, {
        'health': status,
        'checkedAt': DateTime.now().millisecondsSinceEpoch,
      }, validate: lease.check);
      lease.check();
    } finally {
      observation?.close();
      lease.dispose();
    }
  }

  Future<Book> _probeDetails(
    BookSource source,
    Book book,
    CancellationToken token,
    void Function() authorize,
    LegadoDetailPage? searchPage,
    void Function(LegadoDetailPage) onPage,
  ) async {
    final reuse =
        SourceCertificate.current == null && !store.vault.isPrivate(book.id);
    final details = await _withBookRequestGuard(
      source,
      book,
      token,
      (active, guard) => client.details(
        source,
        book,
        active,
        requestGuard: guard,
        searchPage: reuse ? searchPage : null,
        onLegadoPage: reuse ? onPage : null,
      ),
      allowDisabled: true,
    );
    authorize();
    await _bookPolicy.rememberMetadata(
      book,
      details,
      bookAllowed: bookAllowed,
      authorize: authorize,
      afterCommit: afterBookPolicyCommitForTesting,
    );
    authorize();
    return details;
  }

  Future<void> _probeChapter(
    BookSource source,
    Book book,
    Book details,
    BookChapter chapter,
    CancellationToken token,
    LegadoCatalogPages? catalog,
  ) => _withBookRequestGuard(source, book, token, (active, guard) async {
    if (source.kind == BookKind.text) {
      final body = await client.text(
        source,
        chapter,
        active,
        book: catalog != null || source.legado?.webFile == true
            ? details
            : book,
        catalogPages: catalog,
        onContentTitle: (title) {
          if (!policy.textAllowed(title)) throw const ContentBlocked();
        },
        requestGuard: guard,
      );
      if (body.trim().length < 40 || !policy.textAllowed(body)) {
        throw const FormatException('正文为空、过短或被内容策略拦截');
      }
    } else if (source.kind == BookKind.comic) {
      final imageResponses = <Uri, Document>{};
      final images = await client.chapterImages(
        source,
        chapter,
        active,
        book: details,
        requestGuard: guard,
        onImageResponse: (uri, document) => imageResponses[uri] = document,
      );
      if (images.isEmpty) throw const FormatException('章节没有可阅读的图片');
      final address = images.first;
      final sample =
          imageResponses[address] ??
          await client.fetchChapterImage(
            source,
            address,
            active,
            chapter: chapter,
            maxBytes: BookResourceLimits.imageBytes,
            requestGuard: guard,
          );
      if (sample.contentType?.toLowerCase().startsWith('image/') != true) {
        throw const FormatException('章节图片地址未返回图片');
      }
      await validateReadableBookImage(images.first, sample.bytes);
    } else {
      final (uri, bytes) = await client.sampleAudio(
        source,
        chapter,
        active,
        book: book,
        requestGuard: guard,
      );
      audiobookExtension(bytes, isM4b: uri.path.toLowerCase().endsWith('.m4b'));
    }
    active.check();
  }, allowDisabled: true);
}

import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import '../../../../core/network/cancellation_token.dart';
import '../../../../core/network/document_client.dart';
import '../../../../core/network/header_policy.dart';
import 'legado_cookies.dart';
import '../../domain/book.dart';
import '../../domain/book_search.dart';
import '../../domain/legado_source.dart';
import '../../domain/legado_reading_queries.dart';
import '../../domain/legado_web_options.dart';
import '../book_chapter_pages.dart';
import '../book_mixed_content.dart';
import 'legado_encoding.dart';
import 'legado_illustrations.dart';
import 'legado_ajax_batch.dart';
import 'legado_memory.dart';
import 'legado_replay.dart';
import 'legado_cache.dart';
import '../book_download_retry.dart';
import '../book_request_guard.dart';
import '../book_resource_limits.dart';
import '../book_download_evidence.dart';
import '../local_book.dart';
import '../rich_book.dart' show parseEpubBookOffThread;
import 'legado_content_batch.dart';
import 'legado_request.dart';
import 'legado_rate.dart';
import 'kuwo_discovery.dart';
import 'legado_rule_tokens.dart';
import 'legado_browser.dart';
import 'legado_script.dart';
import 'legado_search_session.dart';
import 'legado_subscription.dart';
import 'legado_web_fetch.dart';
import 'legado_worker.dart';
import 'legado_zip.dart';
import 'legado_ttf.dart';
import 'yuque_book_list.dart';

part 'legado_downloads.dart';
part 'legado_chapter_pages.dart';
part 'legado_web_file.dart';
part 'legado_web_calls.dart';
part 'legado_state.dart';
part 'legado_headers.dart';
part 'legado_http.dart';
part 'legado_reading_requests.dart';
part 'legado_book_lookup.dart';

typedef LegadoCookiesFor = LegadoCookieRequest? Function(BookSource, Book?);

final class LegadoBookClient {
  const LegadoBookClient(
    this.network, {
    this.allowPage,
    this.allowChapter,
    this.scriptMemory,
    this.siteCookies,
    this.readingApproval,
    this.bookLocation,
  });
  final LegadoSourceMemory? Function(BookSource, Book?)? scriptMemory;
  final bool Function(BookSource, Uri)? allowPage, allowChapter;
  final DocumentClient network;
  final LegadoCookiesFor? siteCookies;
  final LegadoReadingApproval? readingApproval;
  final Uri? Function(BookSource, Book)? bookLocation;

  Future<List<LegadoCategory>> categories(
    BookSource source,
    CancellationToken token, {
    bool Function(LegadoCategory)? allowCategory,
    void Function(LegadoCategory)? onDenied,
    bool allowDiscoveryNetworkExpansion = true,
  }) async {
    final spec = source.legado!;
    if (!spec.enabledExplore ||
        (source.format == BookFormat.feed && !source.isLegadoTextFeed)) {
      return [];
    }
    final denied = <String>{};
    if (allowCategory != null) {
      for (final category in spec.categories) {
        if (!allowCategory(category)) {
          denied.add(category.address);
          onDenied?.call(category);
        }
      }
    }
    if (isKuwoAuditedDiscovery(source)) {
      if (denied.contains(spec.categories.single.address)) return [];
      final request = LegadoRequest.parse(
        source,
        source.endpoint,
        spec.categories.single.address,
      );
      final document = await _fetch(
        source,
        request,
        token,
        maxBytes: 512 * 1024,
        allowRedirects: allowDiscoveryNetworkExpansion,
      );
      token.check();
      return parseKuwoCategories(document.legadoText);
    }
    return _exploreEntries(
      source,
      token,
      denied,
      allowDiscoveryNetworkExpansion,
    );
  }

  Future<BookDiscoveryPage> discover(
    BookSource source,
    CancellationToken token, {
    LegadoCategory? category,
    int page = 1,
    String? cursor,
    Map<String, String>? pageVariables,
    bool allowDiscoveryNetworkExpansion = true,
  }) async {
    final variables = <String, String>{
      if (cursor != null &&
          source.kind == BookKind.text &&
          source.legado!.sharesExplore)
        ...?pageVariables,
    };
    final options = category != null
        ? [category.address]
        : (await categories(
            source,
            token,
            allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
          )).map((item) => item.address);
    final request = cursor == null
        ? await _firstAddress(
            source,
            options,
            token,
            page: page,
            variables: variables,
            allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
          )
        : LegadoRequest.parse(source, source.endpoint, cursor, page: page);
    if (request == null) return (books: <Book>[], next: null);
    final parsed = await _list(
      source,
      request,
      token,
      page: page,
      discovery: true,
      variables: variables,
      allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
    );
    String? next;
    if (parsed.books.isNotEmpty) {
      final link = parsed.links.firstOrNull;
      final nextVariables = Map.of(parsed.variables);
      final nextRequest = link != null
          ? _link(source, parsed.uri, link, page + 1)
          : (source.legado!.rules['nextExplore'] ?? '').isEmpty &&
                category?.paginated == true
          ? await _firstAddress(
              source,
              options,
              token,
              page: page + 1,
              variables: nextVariables,
              allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
            )
          : null;
      token.check();
      if (nextRequest != null && nextRequest.targetKey != request.targetKey) {
        next = nextRequest.targetKey;
        if (pageVariables != null &&
            source.kind == BookKind.text &&
            source.legado!.sharesExplore) {
          pageVariables
            ..clear()
            ..addAll(nextVariables);
        }
      }
    }
    return (books: parsed.books, next: next);
  }

  Future<Book> feedBook(
    BookSource source,
    CancellationToken token, {
    LegadoCategory? category,
    bool allowDiscoveryNetworkExpansion = true,
    BookRequestGuard? requestGuard,
  }) async {
    final spec = source.legado!;
    final choice =
        category ??
        (source.isLegadoTextFeed ? spec.categories.firstOrNull : null);
    final variables = <String, String>{};
    final request = await _firstAddress(
      source,
      [choice?.address ?? spec.search],
      token,
      variables: variables,
      requestGuard: requestGuard,
      allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
    );
    if (request == null) throw const FormatException('订阅未提供可用的分类地址');
    final group = choice?.title ?? '';
    final title = group.isEmpty || spec.categories.length < 2
        ? source.name
        : bookLabel('${source.name} · $group');
    return Book(
      source.id,
      source.kind,
      title,
      '',
      request.uri,
      category: group,
      request: request.reference,
      variables: variables,
    );
  }

  Future<Document> feedDocument(
    BookSource source,
    CancellationToken token, {
    Book? selected,
    BookRequestGuard? requestGuard,
    bool allowRedirects = true,
  }) async {
    final book =
        selected ?? await feedBook(source, token, requestGuard: requestGuard);
    return _fetch(
      source,
      _stored(source, book.uri, book.request),
      token,
      requestGuard: requestGuard,
      allowRedirects: allowRedirects,
    );
  }

  String? _feedTemplate(BookSource source, Book book, LegadoRequest first) {
    final spec = source.legado!;
    if (spec.rules['nextArticles']?.toUpperCase() != 'PAGE') return null;
    final candidates = [
      for (final entry in spec.categories)
        if (entry.title == book.category) entry,
      if (book.category.isEmpty) LegadoCategory('', spec.search),
    ];
    for (final entry in candidates) {
      if (!entry.paginated) continue;
      if (legadoScriptMarker.hasMatch(entry.address) ||
          needsLegadoExpression(entry.address)) {
        if (candidates.length == 1) return entry.address;
        continue;
      }
      final candidate = _link(source, source.endpoint, entry.address, 1);
      if (candidate?.targetKey == first.targetKey) return entry.address;
    }
    return null;
  }

  Future<List<Book>> books(
    BookSource source,
    String query,
    CancellationToken token, {
    LegadoCategory? category,
    int page = 1,
    Uri? bookAddress,
    void Function(BookSource)? authorizeScriptSearch,
    LegadoPageSink? onSearchPage,
    bool Function(Uri)? allowSearchResult,
    bool allowDiscoveryNetworkExpansion = true,
  }) async {
    final spec = source.legado!;
    if (source.format == BookFormat.feed) {
      final book = source.isLegadoTextFeed
          ? await feedBook(
              source,
              token,
              category: category,
              allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
            )
          : Book(source.id, source.kind, source.name, '', source.endpoint);
      final key = bookIdentity(query);
      if (key.isEmpty || bookIdentity(book.title).contains(key)) return [book];
      final articles = await chapters(source, book, token);
      return articles.any((item) => bookIdentity(item.title).contains(key))
          ? [book]
          : [];
    }
    if (bookAddress != null) {
      return _openAddress(
        source,
        bookAddress,
        token,
        onSearchPage: onSearchPage,
        allowNetworkExpansion: allowDiscoveryNetworkExpansion,
      );
    }
    final discovery = query.isEmpty || spec.search.isEmpty;
    final addresses = !discovery
        ? [spec.search]
        : category != null
        ? [category.address]
        : (await categories(
            source,
            token,
            allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
          )).map((item) => item.address);
    final session = !discovery && source.kind == BookKind.text
        ? LegadoSearchSession(source, authorizeScriptSearch)
        : null;
    final cursor = session != null && spec.sharesSearch
        ? scriptMemory?.call(source, null)?.begin(query, page)
        : null;
    final searchVariables = cursor?.variables ?? <String, String>{};
    final request = await _firstAddress(
      source,
      addresses,
      variables: searchVariables,
      session: session,
      token,
      query: query,
      page: page,
      allowDiscoveryNetworkExpansion:
          !discovery || allowDiscoveryNetworkExpansion,
    );
    if (request == null) return [];
    final parsed = await _list(
      source,
      request,
      token,
      query: query,
      page: page,
      variables: searchVariables,
      session: session,
      onSearchPage: discovery ? null : onSearchPage,
      allowSearchResult: discovery ? null : allowSearchResult,
      discovery: discovery,
      allowDiscoveryNetworkExpansion:
          !discovery || allowDiscoveryNetworkExpansion,
    );
    token.check();
    if (cursor != null && parsed.books.isNotEmpty) {
      if (spec.sharesSearchList) cursor.variables.addAll(parsed.variables);
      cursor.commit();
    }
    if (discovery && query.trim().isNotEmpty) {
      final match = BookSearchQuery(query, BookSearchField.all);
      return parsed.books.where((book) => match.rank(book) != null).toList();
    }
    return parsed.books;
  }

  Future<
    ({
      Uri uri,
      List<Book> books,
      List<String> links,
      Map<String, String> variables,
    })
  >
  _list(
    BookSource source,
    LegadoRequest request,
    CancellationToken token, {
    String query = '',
    required int page,
    required bool discovery,
    required Map<String, String> variables,
    LegadoSearchSession? session,
    LegadoPageSink? onSearchPage,
    bool Function(Uri)? allowSearchResult,
    bool allowDiscoveryNetworkExpansion = true,
  }) async {
    Future<Document> fetch(BookSource site) => _fetch(
      site,
      request,
      token,
      search: session,
      formRedirect:
          identical(source, site) &&
              session != null &&
              allowSearchResult != null &&
              session.canOpenResult(request, allowSearchResult)
          ? allowSearchResult
          : null,
      query: query,
      page: page,
      bindings: variables,
      requestGuard: session != null && session.hasPostLocation
          ? (uri, _) => session.checkPostResult(uri)
          : null,
      allowRedirects:
          session?.hasPostLocation != true &&
          identical(site, source) &&
          (!discovery || allowDiscoveryNetworkExpansion),
    );
    final document = session == null
        ? await fetch(source)
        : await session.load(request, fetch, helper: false);
    final reference =
        session?.resultReference(request, document) ??
        _resultReference(source, request, document);
    final parsed = await _run(
      LegadoJob(
        source,
        document.uri,
        LegadoOperation.books,
        input: document.legadoText,
        address: reference,
        variables: variables,
        query: query,
        page: page,
        discovery: discovery,
      ),
      token,
      allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
    );
    _offerSearchPage(
      source,
      request,
      document,
      parsed.books,
      onSearchPage,
      reference,
    );
    return (
      uri: document.uri,
      books: parsed.books,
      links: parsed.links,
      variables: parsed.variables,
    );
  }

  Future<List<BookChapter>> chapters(
    BookSource source,
    Book book,
    CancellationToken token, {
    BookRequestGuard? requestGuard,
    Future<void> Function(Document)? onDetail,
    LegadoDetailPage? detailPage,
    LegadoBookLookup? lookup,
    void Function(LegadoCatalogPages)? onCatalogPages,
    int pageConcurrency = 4,
  }) async {
    if (source.legado!.webFile) {
      final file = await _openFile(source, book, token, requestGuard);
      return file.chapters.toList();
    }
    final articles = source.format == BookFormat.feed;
    var first =
        articles &&
            (!source.isLegadoTextFeed ||
                (book.uri == source.endpoint &&
                    book.request.isEmpty &&
                    book.category.isEmpty))
        ? await _firstAddress(
            source,
            [source.legado!.search, ...source.legado!.explore],
            token,
            requestGuard: requestGuard,
          )
        : _stored(source, book.uri, book.request);
    if (first == null) return [];
    final opening = await _catalogOpening(
      source,
      book,
      first,
      token,
      requestGuard,
      lookup,
      detailPage,
    );
    first = opening.request;
    final previous = opening.document;
    final queries = opening.queries;
    final feedTemplate = source.isLegadoTextFeed
        ? _feedTemplate(source, book, first)
        : null;
    final reverseRule =
        !articles && (source.legado!.rules['chapters'] ?? '').startsWith('-');
    final keepLast = !articles && source.kind == BookKind.text && !reverseRule;
    final chapters = <String, BookChapter>{};
    final scheduled = <String>{first.targetKey};
    final queue = <LegadoRequest>[first];
    var volume = '';
    final textCatalog = !articles && source.kind == BookKind.text;
    final catalogPages =
        onCatalogPages != null &&
            textCatalog &&
            requestGuard != null &&
            source.format == BookFormat.html &&
            source.legado!.headerScript.isEmpty &&
            !source.legado!.separateReading &&
            siteCookies?.call(source, book) == null
        ? LegadoCatalogPages._(source, book)
        : null;
    var indexed = false;
    var separateToc = false;
    Uri? tocUri;
    var variables = opening.variables;
    var variableSize = 0;
    var index = 0;
    while (index < queue.length) {
      // Only pages with known addresses may be fetched in parallel. Parse
      // them in order so the volume inherited from a previous page is stable.
      final firstCatalog = index == 1 && separateToc
          ? queries?.catalog(
              this,
              source,
              book,
              queue[index],
              requestGuard,
              token,
            )
          : null;
      final documents = await Future.wait([
        for (final (offset, next)
            in queue.skip(index).take(pageConcurrency.clamp(1, 8)).indexed)
          if (index == 0 && offset == 0 && previous != null)
            Future<Document>.value(previous)
          else if (offset == 0 && firstCatalog != null)
            Future<Document>.value(firstCatalog)
          else
            _fetch(
              source,
              next,
              token,
              page: index + offset + (separateToc ? 0 : 1),
              book: book,
              maxBytes: articles
                  ? 2 * 1024 * 1024
                  : bookChapterCatalogPageBytes,
              requestGuard: requestGuard,
            ),
      ]);
      for (final document in documents) {
        token.check();
        final page = index + (separateToc ? 0 : 1);
        final html = document.legadoText;
        if (index == 0 && !articles) await onDetail?.call(document);
        if (page == 1 && !articles) tocUri = document.uri;
        final result = await _run(
          LegadoJob(
            source,
            document.uri,
            articles ? LegadoOperation.articles : LegadoOperation.toc,
            input: html,
            page: page,
            getNextPage: !indexed,
            address: separateToc || (index > 0 && textCatalog)
                ? queue[index].targetKey
                : '',
            tocUri: tocUri,
            variables: variables,
            book: book,
            volume: volume,
          ),
          token,
          detailQueries: index == 0 ? queries : null,
          located: opening.located,
          resolvedToc: index == 0 ? opening.resolvedToc : null,
          requestGuard: requestGuard,
        );
        variables = result.variables;
        catalogPages?._remember(queue[index], document, result.chapters);
        if (result.separateToc) separateToc = true;
        if (!articles &&
            source.kind == BookKind.text &&
            index > 0 &&
            result.chapters.isEmpty &&
            result.links.isEmpty &&
            chapters.isNotEmpty &&
            result.lastVolume == volume) {
          throw FormatException('目录第$page页没有可解析的章节，未覆盖原目录');
        }
        volume = result.lastVolume ?? volume;
        final previousCount = chapters.length;
        for (final item in result.chapters) {
          // Legado deduplicates in reading order from the last occurrence
          // for normal rules and from the first for minus-prefixed rules.
          if (chapters[item.id] case final previous?) {
            if (!keepLast) continue;
            chapters.remove(item.id);
            for (final pair in previous.variables.entries) {
              variableSize -= pair.key.length + pair.value.length;
            }
          }
          if (chapters.length == bookTransferCatalogLimit) {
            throw const FormatException(
              '目录超过 $bookTransferCatalogLimit 章，未完整加载',
            );
          }
          for (final pair in item.variables.entries) {
            variableSize += pair.key.length + pair.value.length;
            if (variableSize > 1024 * 1024) {
              throw const FormatException('目录变量超过大小限制，未覆盖原目录');
            }
          }
          chapters[item.id] = item;
        }
        if (feedTemplate != null && chapters.length > previousCount) {
          final bindings = Map.of(variables);
          final more = await _firstAddress(
            source,
            [feedTemplate],
            token,
            variables: bindings,
            page: page + 1,
            requestGuard: requestGuard,
          );
          if (more != null && scheduled.add(more.targetKey)) {
            if (queue.length >= BookChapterPages.maxPages) {
              throw const FormatException('订阅分页超过安全上限，未完整加载');
            }
            queue.add(more);
            variables = bindings;
          }
        }
        final beforeLinks = queue.length;
        if (textCatalog && queue[index].reference.isEmpty) {
          scheduled.add(document.uri.toString());
        }
        for (final address in result.links) {
          if (address.startsWith('#') ||
              address.isEmpty ||
              RegExp(
                r'^javascript:(?:;|void\(0\);?)$',
                caseSensitive: false,
              ).hasMatch(address)) {
            continue;
          }
          final request = LegadoRequest.parse(
            source,
            document.uri,
            address,
            page: result.separateToc ? 1 : page + 1,
          );
          if (!scheduled.add(request.targetKey)) continue;
          if (queue.length >= bookChapterPageLimit) {
            throw const FormatException('目录分页超过安全上限，未完整加载');
          }
          queue.add(request);
        }
        // A script can generate the entire index from a first-page marker.
        // Static navigation bars may instead be sliding windows.
        if (textCatalog &&
            page == 1 &&
            queue.length - beforeLinks > 1 &&
            legadoScriptMarker.hasMatch(
              source.legado!.rules['nextToc'] ?? '',
            )) {
          indexed = true;
        }
        index++;
      }
    }
    // The leading minus applies to the complete catalog, even when the
    // first document is a separate detail page. Preserve volume annotations.
    final items = chapters.values.toList();
    final reverseBook =
        !articles &&
        source.kind == BookKind.text &&
        variables['book.reverseToc'] == '1';
    var ordered = reverseRule != reverseBook ? items.reversed.toList() : items;
    final spec = source.legado!;
    if (!articles &&
        book.kind == BookKind.text &&
        (spec.chapterFields['formatJs'] ?? '').isNotEmpty &&
        ordered.isNotEmpty) {
      // Title formatting is optional. A bad expression must not discard a
      // valid catalogue, or change which URLs the downloader will visit.
      try {
        ordered = (await runLegadoJob(
          LegadoJob(
            source,
            book.uri,
            LegadoOperation.formatToc,
            chapters: ordered,
          ),
          token,
        )).chapters;
      } on FormatException {
        token.check();
      }
    }
    if (book.kind == BookKind.text &&
        (source.hasLegadoBatch ||
            spec.rules.values.any(
              (r) =>
                  r.contains('chapter.index') ||
                  r.contains('durChapterIndex') ||
                  r.contains('getIndex('),
            ) ||
            spec.library.contains('chapter.index'))) {
      for (var i = 0; i < ordered.length; i++) {
        ordered[i] = ordered[i].forDownload(position: i, keepBody: true);
      }
    }
    if (spec.readsNavigation &&
        tocUri != null &&
        allowPage?.call(source, tocUri) == true) {
      scriptMemory?.call(source, book)?.directory(book, tocUri);
    }
    if (lookup != null) {
      final located = opening.located;
      lookup._check(located ?? book);
      lookup._located = located;
    }
    if (catalogPages != null && catalogPages._pages.isNotEmpty) {
      onCatalogPages?.call(catalogPages);
    }
    return book.kind == BookKind.text &&
            (spec.readsNavigation ||
                (spec.rules['nextContent'] ?? '').isNotEmpty)
        ? withChapterBoundaries(ordered, stopAtFirst: textCatalog)
        : ordered;
  }

  Future<Book> details(
    BookSource source,
    Book book,
    CancellationToken token, {
    BookRequestGuard? requestGuard,
    void Function(LegadoDetailPage)? onPage,
    LegadoDetailPage? searchPage,
    LegadoBookLookup? lookup,
  }) => _details(
    source,
    book,
    token,
    requestGuard: requestGuard,
    onPage: onPage,
    searchPage: searchPage,
    lookup: lookup,
  );

  Future<Map<String, String>> contentBatch(
    BookSource source,
    Book book,
    List<BookChapter> items,
    CancellationToken token, {
    required BookRequestGuard requestGuard,
  }) async {
    if (!source.hasLegadoBatch ||
        items.isEmpty ||
        items.length > LegadoContentBatch.maxChapters) {
      return const {};
    }
    for (final item in items) {
      final checked = _stored(source, item.uri, item.request);
      requestGuard(checked.uri, checked.reference);
    }
    final base = source.requestTarget(book.uri);
    final result = await _run(
      LegadoJob(
        source,
        base,
        LegadoOperation.contentBatch,
        book: book,
        chapter: items.first,
        chapters: items,
      ),
      token,
      requestGuard: requestGuard,
    );
    token.check();
    return result.batchContent;
  }

  Future<String> text(
    BookSource source,
    BookChapter chapter,
    CancellationToken token, {
    Book? book,
    BookRequestGuard? requestGuard,
    LegadoCatalogPages? catalogPages,
    void Function(String)? onContentTitle,
    void Function(List<BookChapterSegment>)? onSegments,
  }) async {
    if (source.legado!.webFile) {
      if (book == null) throw const FormatException('缺少电子书文件的来源信息');
      return _fileText(source, book, chapter, token, requestGuard);
    }
    if (chapter.body.isNotEmpty) return chapter.body;
    if (chapter.catalogTitle.isNotEmpty) {
      chapter = chapter.forDownload(
        formattedTitle: chapter.ruleTitle,
        originalTitle: '',
      );
    }
    if (source.format == BookFormat.feed &&
        !isWikiArticle(source, chapter.uri) &&
        (source.legado!.rules['content'] ?? '').isEmpty) {
      final series =
          book ??
          Book(source.id, source.kind, source.name, '', source.endpoint);
      final item = (await chapters(
        source,
        series,
        token,
        requestGuard: requestGuard,
      )).where((item) => item.id == chapter.id).firstOrNull;
      if (item != null && item.body.isNotEmpty) return item.body;
      throw const FormatException('订阅没有提供此篇正文规则');
    }
    return _readPages(
      source,
      chapter,
      token,
      book: book,
      requestGuard: requestGuard,
      catalogPages: catalogPages,
      onContentTitle: onContentTitle,
      onSegments: onSegments,
    );
  }

  Future<List<Uri>> images(
    BookSource source,
    BookChapter chapter,
    CancellationToken token, {
    Book? book,
    BookRequestGuard? requestGuard,
    void Function(Uri, Document)? onImageResponse,
  }) async {
    var next = _stored(source, chapter.uri, chapter.request);
    final visited = <String>{};
    final images = <Uri>{};
    for (var page = 1; page <= 10 && visited.add(next.targetKey); page++) {
      final document = await _fetch(
        source,
        next,
        token,
        maxBytes: BookResourceLimits.imageBytes,
        requestGuard: requestGuard,
      );
      token.check();
      if (document.contentType?.toLowerCase().startsWith('image/') == true) {
        final address = source.requestTarget(document.uri, media: true);
        requestGuard?.call(address, null);
        images.add(address);
        onImageResponse?.call(address, document);
        break;
      }
      final result = await _run(
        LegadoJob(
          source,
          document.uri,
          LegadoOperation.images,
          input: document.legadoText,
          page: page,
          book: book,
          chapter: chapter,
        ),
        token,
        requestGuard: requestGuard,
      );
      if (result.links.isEmpty) {
        throw const FormatException('Legado 章节分页未返回可阅读的图片');
      }
      for (final link in result.links) {
        final image = source.resolve(document.uri, link, media: true);
        requestGuard?.call(image, null);
        images.add(image);
        if (images.length > BookResourceLimits.chapterImages) {
          throw const FormatException('章节图片数量超过限制，未完整获取');
        }
      }
      if (next.uri != document.uri) visited.add(document.uri.toString());
      final more = result.nextContentLinks
          .map(
            (link) =>
                LegadoRequest.parse(source, document.uri, link, page: page + 1),
          )
          .where((link) => !visited.contains(link.targetKey))
          .firstOrNull;
      if (more == null) break;
      if (page == 10) {
        throw const FormatException('章节分页超过限制，图片未完整获取');
      }
      next = more;
    }
    if (images.length > BookResourceLimits.chapterImages) {
      throw const FormatException('章节图片数量超过限制，未完整获取');
    }
    return images.toList();
  }

  Future<Document> imageDocument(
    BookSource source,
    BookChapter chapter,
    CancellationToken token, {
    required int maxBytes,
    BookRequestGuard? requestGuard,
  }) {
    final media = isBookImageAddress(chapter.uri);
    return _fetch(
      source,
      _stored(source, chapter.uri, chapter.request, media: media),
      token,
      media: media,
      maxBytes: maxBytes,
      requestGuard: requestGuard,
    );
  }

  Future<Uri> audio(
    BookSource source,
    BookChapter chapter,
    CancellationToken token, {
    Book? book,
    BookRequestGuard? requestGuard,
  }) async {
    if ((source.legado!.rules['content'] ?? '').isEmpty) {
      final uri = source.requestTarget(chapter.uri, media: true);
      requestGuard?.call(uri, chapter.request);
      return uri;
    }
    final document = await _fetch(
      source,
      _stored(source, chapter.uri, chapter.request),
      token,
      requestGuard: requestGuard,
    );
    final result = await _run(
      LegadoJob(
        source,
        document.uri,
        LegadoOperation.audio,
        input: document.legadoText,
        book: book,
        chapter: chapter,
      ),
      token,
      requestGuard: requestGuard,
    );
    if (result.links.isEmpty) {
      throw const FormatException('Legado 规则未提取到已授权域名的音频');
    }
    final uri = source.requestTarget(
      Uri.parse(result.links.first),
      media: true,
    );
    requestGuard?.call(uri, null);
    return uri;
  }

  Future<LegadoRequest?> _firstAddress(
    BookSource source,
    Iterable<String> options,
    CancellationToken token, {
    Map<String, String>? variables,
    LegadoSearchSession? session,
    String query = '',
    int page = 1,
    bool allowDiscoveryNetworkExpansion = true,
    BookRequestGuard? requestGuard,
  }) async {
    FormatException? invalid;
    for (final address in options.where((address) => address.isNotEmpty)) {
      token.check();
      try {
        final result =
            legadoScriptMarker.hasMatch(address) ||
                needsLegadoExpression(address) ||
                source.kind == BookKind.text &&
                    source.legado!.usesUrlScripts &&
                    LegadoSource.declaresUrlScript(address)
            ? await _run(
                LegadoJob(
                  source,
                  source.endpoint,
                  LegadoOperation.address,
                  address: address,
                  variables: variables ?? const {},
                  query: query,
                  page: page,
                ),
                token,
                allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
                requestGuard: requestGuard,
                session: session,
              )
            : LegadoPage(links: [address]);
        for (final value in result.links) {
          try {
            final request =
                session?.parse(value, query, page) ??
                LegadoRequest.parse(
                  source,
                  source.endpoint,
                  value,
                  key: query,
                  page: page,
                );
            variables?.addAll(result.variables);
            return request;
          } on FormatException catch (error) {
            invalid = error;
          }
        }
      } on FormatException catch (error) {
        invalid = error;
      }
    }
    if (invalid != null) throw invalid;
    return null;
  }

  Future<LegadoPage> _run(
    LegadoJob job,
    CancellationToken token, {
    _DetailQueries? detailQueries,
    Book? located,
    Uri? chapterBookUri,
    Future<Map<String, Object>> Function()? reGetBook,
    bool resolveToc = false,
    String? resolvedToc,
    LegadoSearchSession? session,
    bool allowDiscoveryNetworkExpansion = true,
    BookRequestGuard? requestGuard,
  }) async {
    if (isRepairedYuqueBookList(job.source) &&
        const {
          LegadoOperation.books,
          LegadoOperation.details,
          LegadoOperation.toc,
        }.contains(job.operation)) {
      if (job.uri.toString() != job.source.endpoint.toString()) {
        throw const FormatException('语雀书单页面地址不符');
      }
      job = LegadoJob(
        job.source,
        job.uri,
        job.operation,
        input: normalizeYuqueBookList(job.input),
        tocUri: job.tocUri,
        address: job.address,
        query: job.query,
        page: job.page,
        volume: job.volume,
        variables: job.variables,
        discovery: job.discovery,
        getNextPage: job.getNextPage,
        book: job.book,
        chapter: job.chapter,
      );
    }
    void checkUrlScripts() {
      if (job.source.kind == BookKind.text &&
          job.source.legado!.usesUrlScripts &&
          allowPage?.call(job.source, job.source.endpoint) != true) {
        throw const FormatException('请在书源管理中确认请求和响应脚本');
      }
    }

    checkUrlScripts();
    final state = await _LegadoState.open(
      this,
      job,
      token,
      allowDiscoveryNetworkExpansion,
    );
    final cookieScope =
        allowDiscoveryNetworkExpansion &&
            job.uri.origin == job.source.endpoint.origin
        ? siteCookies?.call(job.source, job.book)
        : null;
    final documents = <String, String>{
      if (job.operation == LegadoOperation.preUpdate)
        '\x00lookup': reGetBook == null ? 'off' : 'pending',
      if (resolveToc) '\x00resolveToc': '',
      '\x00resolvedToc': ?resolvedToc,
      if (chapterBookUri != null) '\x00located': chapterBookUri.toString(),
      if (located != null) ...{
        '\x00located': located.uri.toString(),
        '\x00locatedRequest': located.request,
      },
      if (cookieScope != null) '\x00cookieReset': 'ready',
      if (state.variable != null) '\x00source': state.variable!,
    };
    final rendered = <Uri, Document>{};
    final batch = LegadoAjaxBatch();
    final reading = _ReadingRequests(this, job, requestGuard, detailQueries);
    final replay = LegadoReplay();
    final allowedPage = allowPage;
    final webRules =
        job.source.kind == BookKind.text &&
            job.source.legado!.usesWebJsRules &&
            job.uri.origin == job.source.endpoint.origin &&
            allowedPage != null &&
            allowedPage(job.source, job.uri)
        ? LegadoPageResources(
            network,
            job.source,
            job.uri,
            token,
            allowed: allowedPage,
            allowResources: allowDiscoveryNetworkExpansion,
            requestGuard: requestGuard,
          )
        : null;
    bool fontsApproved() =>
        job.source.kind == BookKind.text &&
        job.source.legado!.usesFonts &&
        allowPage?.call(job.source, job.source.endpoint) == true;
    bool zipApproved() =>
        job.source.kind == BookKind.text &&
        job.source.legado!.usesZip &&
        allowPage?.call(job.source, job.source.endpoint) == true;
    bool cipherApproved() =>
        job.source.legado!.usesRuleCipher &&
        allowPage?.call(job.source, job.source.endpoint) == true;
    for (var attempt = 0; ; attempt++) {
      try {
        webRules?.check();
        final allowed = cipherApproved();
        final zip = zipApproved();
        final fonts = fontsApproved();
        checkUrlScripts();
        if (job.operation == LegadoOperation.books &&
            job.source.kind == BookKind.text &&
            job.source.legado!.listRequests.isNotEmpty) {
          final enabled =
              attempt < 3 &&
              allowDiscoveryNetworkExpansion &&
              job.uri.origin == job.source.endpoint.origin &&
              allowPage?.call(job.source, job.uri) == true;
          documents[LegadoNeedsDocument.listBudget] = enabled
              ? batch.remaining.toString()
              : '0';
        }
        final page = await runLegadoJob(
          job.withDocuments(documents),
          token,
          allowRuleCipher: allowed,
          allowZip: zip,
          allowFonts: fonts,
          webRuleResources: webRules?.documents,
          replay: replay,
          onSourceUpdate: (value) => state.update = value,
          cache: state.frame,
          onCacheUpdate: (value) => state.result = value,
        );
        checkUrlScripts();
        webRules?.check();
        if (fonts && !fontsApproved()) throw const RequestCancelled();
        if (zip && !zipApproved()) throw const RequestCancelled();
        if (allowed && !cipherApproved()) throw const RequestCancelled();
        await state.publish();
        return page;
      } on LegadoNeedsDocument catch (pending) {
        if (pending.mode == 'webRuleResource' && webRules != null) {
          await webRules.load(pending);
          // Resource replay has its own, per-document limit.
          attempt--;
          continue;
        }
        if (pending.mode == 'reGetBook' &&
            reGetBook != null &&
            documents['\x00lookup'] == 'pending') {
          token.check();
          documents['\x00lookup'] = jsonEncode(await reGetBook());
          token.check();
          attempt--;
          continue;
        }
        if (pending.mode == 'cookieReset' &&
            cookieScope != null &&
            documents['\x00cookieReset'] == 'ready') {
          token.check();
          cookieScope.reset();
          documents['\x00cookieReset'] = 'done';
          attempt--;
          continue;
        }
        if (!allowDiscoveryNetworkExpansion) {
          throw const FormatException('成人过滤期间发现规则不支持脚本辅助网络请求');
        }
        final step =
            job.operation == LegadoOperation.toc &&
            job.source.kind == BookKind.text &&
            job.source.legado!.walksCatalog &&
            pending.mode == 'ajax' &&
            pending.batch.isEmpty;
        if (attempt >= (step ? 12 : 3) || documents.containsKey(pending.key)) {
          throw const FormatException('Legado 脚本请求超过限制');
        }
        if (pending.mode == 'zip' || pending.mode == 'font') {
          if (pending.mode == 'zip' ? !zipApproved() : !fontsApproved()) {
            throw const RequestCancelled();
          }
          final uri = job.source.resolve(job.source.endpoint, pending.address);
          final request = LegadoRequest.parse(job.source, uri, uri.toString());
          if (request.uri != uri ||
              request.reference.isNotEmpty ||
              request.web != null ||
              request.form != null ||
              request.json != null) {
            throw const FormatException('压缩包和字体仅支持本站普通地址');
          }
          final response = await _fetch(
            job.source,
            request,
            token,
            binaryHelper: pending.mode,
            book: job.book,
            requestGuard: requestGuard,
          );
          token.check();
          documents[pending.key] = response.legadoText;
          continue;
        }
        if (pending.browser) {
          documents[pending.key] = await _browserCall(
            job,
            pending,
            token,
            requestGuard,
          );
          continue;
        }
        if (pending.render != null) {
          documents[pending.key] = await _renderCall(
            job,
            pending,
            token,
            requestGuard,
            rendered,
          );
          continue;
        }
        bool approved(Uri target) =>
            job.source.hasLegadoHelpers &&
            job.source.legado!.readsResponses &&
            allowPage?.call(job.source, target) == true;
        if (step || pending.batch.isNotEmpty) {
          await batch.load(
            job,
            step ? [pending.address] : pending.batch,
            documents,
            token,
            catalogStep: step,
            listDetails: pending.mode == 'list',
            allowReadingQuery: reading.accepts,
            approved: pending.mode == 'list'
                ? (target) => _allowListDetail(job.source, target)
                : step
                ? (target) =>
                      target.scheme == 'https' &&
                      target.origin == job.source.endpoint.origin &&
                      allowPage?.call(job.source, target) == true
                : approved,
            guard: requestGuard,
            fetch: (request, budget, active) =>
                request.form != null || request.json != null
                ? reading.submit(request, budget, active)
                : _fetch(
                    job.source,
                    request,
                    active,
                    maxBytes: budget,
                    book: job.book,
                    requestGuard: requestGuard,
                    allowRedirects: false,
                    checkBatch: true,
                  ),
          );
          continue;
        }
        await _resolveScriptDocument(
          job,
          pending,
          token,
          documents,
          session,
          requestGuard,
          approved,
          reading,
        );
      }
    }
  }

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
    final document = await network.get(
      target,
      cancellation: token,
      maxBytes: 2 * 1024 * 1024,
      networkTimeout: const Duration(seconds: 12),
      validateTarget: check,
      mapRedirect: (_) => throw const FormatException('独立正文站不能跳转'),
    );
    check(document.uri);
    return document;
  }

  Future<Document> _fetch(
    BookSource source,
    LegadoRequest request,
    CancellationToken token, {
    int maxBytes = 2 * 1024 * 1024,
    bool allowRedirects = true,
    bool media = false,
    bool chapterPage = false,
    String query = '',
    int page = 1,
    Book? book,
    BookChapter? chapter,
    Map<String, String>? bindings,
    LegadoSearchSession? search,
    bool Function(Uri)? formRedirect,
    bool checkBatch = false,
    LegadoBookLookup? lookup,
    String? binaryHelper,
    DocumentProbe? probe,
    BookRequestGuard? requestGuard,
  }) async {
    final owner = search?.source ?? source;
    final font = binaryHelper == 'font';
    final binary = request.zip || binaryHelper != null;
    final limit = font ? LegadoTtf.byteLimit : legadoZipLimit;
    void requireBinary(Uri target) {
      if (!binary) return;
      if (!identical(owner, source) ||
          (font ? source.legado?.usesFonts : source.legado?.usesZip) != true ||
          media ||
          probe != null ||
          request.web != null ||
          allowPage?.call(source, target) != true) {
        throw FormatException(font ? '请在书源管理中确认字体读取' : '请在书源管理中确认 ZIP 读取');
      }
    }

    // A reviewed search alone does not authorize the reading origin. This
    // guard also covers retries, discovery, direct links and chapter fetches.
    void requireReadingSite(Uri target) {
      if (owner.legado?.separateReading == true &&
          identical(owner, source) &&
          allowPage?.call(owner, target) != true) {
        throw const FormatException('请在书源管理中确认阅读站点');
      }
    }

    if (request.bodyScript.isNotEmpty) {
      _requireResponseScript(source, owner, request.uri);
    }
    requireReadingSite(request.uri);
    requireBinary(request.uri);
    if (owner.legado?.concurrentRate != null) {
      await waitForLegadoRate(network, owner, token);
      token.check();
      if (search != null &&
          (!identical(owner, source) || owner.needsSearchReview)) {
        search.authorize?.call(source);
      }
    }
    if (formRedirect != null && !formRedirect(request.uri)) {
      throw const RequestCancelled();
    }
    if ((probe != null || checkBatch) &&
        allowPage?.call(owner, request.uri) != true) {
      throw const RequestCancelled();
    }
    final dynamicHeaders =
        source.kind == BookKind.text &&
            source.legado!.headerScript.isNotEmpty &&
            request.uri.origin == source.endpoint.origin
        ? await publicHeaders(source, request.uri, token, search: search)
        : const <String, String>{};
    final cookies =
        !media &&
            identical(source, owner) &&
            request.uri.origin == source.endpoint.origin
        ? siteCookies?.call(source, book)
        : null;
    final response = _requestDocument(
      source,
      request,
      token,
      maxBytes: binary ? maxBytes.clamp(1, limit) : maxBytes,
      allowRedirects: !binary && allowRedirects,
      media: media,
      requestGuard:
          binary ||
              owner.legado?.separateReading == true && identical(owner, source)
          ? (target, reference) {
              requireReadingSite(target);
              requireBinary(target);
              requestGuard?.call(target, reference);
            }
          : requestGuard,
      probe: probe,
      captureRedirect: formRedirect != null,
      cookies: cookies,
      dynamicHeaders: dynamicHeaders,
    );
    var document = await (lookup == null ? response : lookup._watch(response));
    requireReadingSite(document.uri);
    if (binary) {
      token.check();
      requireBinary(document.uri);
      if (document.uri != request.uri || document.statusCode != 200) {
        throw const FormatException('书源二进制资源请求未成功');
      }
      return Document(
        document.uri,
        ascii.encode(
          font ? base64.encode(document.bytes) : legadoZipHex(document.bytes),
        ),
        contentType: 'text/plain; charset=utf-8',
      );
    }
    if (probe != null || search?.inspecting(request) == true) return document;
    if (formRedirect != null && search != null && document.statusCode != 200) {
      document = await _followSearchForm(
        source,
        request,
        document,
        token,
        search,
        formRedirect,
        book: book,
        requestGuard: requestGuard,
        maxBytes: maxBytes,
      );
    }
    if (request.bodyScript.isNotEmpty) {
      return _responseBody(
        source,
        owner,
        request,
        document,
        token,
        maxBytes,
        query: query,
        page: page,
        book: book,
        chapter: chapter,
        bindings: bindings,
      );
    }
    final web = request.web;
    final allowed = allowPage;
    if (media ||
        web == null ||
        allowed == null ||
        !allowed(source, document.uri)) {
      return document;
    }
    return renderLegadoDocument(
      network,
      source,
      document,
      web,
      token,
      maxBytes: maxBytes,
      allowResources: allowRedirects,
      chapterPage: chapterPage,
      contentScript: chapterPage ? source.legado!.rules['contentWebJs'] : null,
      allowed: allowed,
      requestGuard: requestGuard,
    );
  }
}

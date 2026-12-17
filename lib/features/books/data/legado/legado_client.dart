import 'dart:convert';
import 'dart:isolate';

import 'package:crypto/crypto.dart';

import '../../../../core/network/cancellation_token.dart';
import '../../../../core/network/document_client.dart';
import '../../../../core/network/header_policy.dart';
import '../../domain/book.dart';
import '../../domain/book_search.dart';
import '../../domain/legado_source.dart';
import '../../domain/legado_web_options.dart';
import '../book_chapter_pages.dart';
import '../book_mixed_content.dart';
import 'legado_encoding.dart';
import 'legado_illustrations.dart';
import 'legado_ajax_batch.dart';
import 'legado_memory.dart';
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
import 'yuque_book_list.dart';

part 'legado_downloads.dart';
part 'legado_web_file.dart';
part 'legado_web_calls.dart';
part 'legado_state.dart';

final class LegadoBookClient {
  const LegadoBookClient(
    this.network, {
    this.allowPage,
    this.allowChapter,
    this.scriptMemory,
  });
  final LegadoSourceMemory? Function(BookSource, Book?)? scriptMemory;
  final bool Function(BookSource, Uri)? allowPage, allowChapter;
  final DocumentClient network;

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
    bool allowDiscoveryNetworkExpansion = true,
  }) async {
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
      allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
    );
    String? next;
    if (parsed.books.isNotEmpty) {
      final link = parsed.links.firstOrNull;
      final nextRequest = link != null
          ? _link(source, parsed.uri, link, page + 1)
          : (source.legado!.rules['nextExplore'] ?? '').isEmpty &&
                category?.paginated == true
          ? await _firstAddress(
              source,
              options,
              token,
              page: page + 1,
              allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
            )
          : null;
      if (nextRequest?.targetKey != request.targetKey) {
        next = nextRequest?.targetKey;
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
      discovery: discovery,
      allowDiscoveryNetworkExpansion:
          !discovery || allowDiscoveryNetworkExpansion,
    );
    token.check();
    if (parsed.books.isNotEmpty) cursor?.commit();
    if (discovery && query.trim().isNotEmpty) {
      final match = BookSearchQuery(query, BookSearchField.all);
      return parsed.books.where((book) => match.rank(book) != null).toList();
    }
    return parsed.books;
  }

  Future<({Uri uri, List<Book> books, List<String> links})> _list(
    BookSource source,
    LegadoRequest request,
    CancellationToken token, {
    String query = '',
    required int page,
    required bool discovery,
    Map<String, String> variables = const {},
    LegadoSearchSession? session,
    bool allowDiscoveryNetworkExpansion = true,
  }) async {
    Future<Document> fetch(BookSource site) => _fetch(
      site,
      request,
      token,
      search: session,
      allowRedirects:
          identical(site, source) &&
          (!discovery || allowDiscoveryNetworkExpansion),
    );
    final document = session == null
        ? await fetch(source)
        : await session.load(request, fetch, helper: false);
    final parsed = await _run(
      LegadoJob(
        source,
        document.uri,
        LegadoOperation.books,
        input: document.legadoText,
        address: request.reference,
        variables: variables,
        query: query,
        page: page,
        discovery: discovery,
      ),
      token,
      allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
    );
    return (uri: document.uri, books: parsed.books, links: parsed.links);
  }

  Future<List<Book>> _openAddress(
    BookSource source,
    Uri address,
    CancellationToken token, {
    bool allowNetworkExpansion = true,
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
    return (await _run(
      LegadoJob(
        source,
        document.uri,
        LegadoOperation.details,
        input: document.legadoText,
      ),
      token,
      allowDiscoveryNetworkExpansion: allowNetworkExpansion,
    )).books;
  }

  Future<List<BookChapter>> chapters(
    BookSource source,
    Book book,
    CancellationToken token, {
    BookRequestGuard? requestGuard,
    Future<void> Function(Document)? onDetail,
    int pageConcurrency = 4,
  }) async {
    if (source.legado!.webFile) {
      final file = await _openFile(source, book, token, requestGuard);
      return file.chapters.toList();
    }
    final articles = source.format == BookFormat.feed;
    final first =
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
    var indexed = false;
    var separateToc = false;
    Uri? tocUri;
    var variables = book.variables;
    var variableSize = 0;
    var index = 0;
    while (index < queue.length) {
      // Only pages with known addresses may be fetched in parallel. Parse
      // them in order so the volume inherited from a previous page is stable.
      final documents = await Future.wait([
        for (final next in queue.skip(index).take(pageConcurrency.clamp(1, 8)))
          _fetch(
            source,
            next,
            token,
            maxBytes: articles ? 2 * 1024 * 1024 : bookChapterCatalogPageBytes,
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
            address: separateToc ? queue[index].targetKey : '',
            tocUri: tocUri,
            variables: variables,
            book: book,
            volume: volume,
          ),
          token,
          requestGuard: requestGuard,
        );
        variables = result.variables;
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
    return book.kind == BookKind.text &&
            (spec.readsNavigation ||
                (spec.rules['nextContent'] ?? '').isNotEmpty)
        ? withChapterBoundaries(ordered)
        : ordered;
  }

  Future<Book> details(
    BookSource source,
    Book book,
    CancellationToken token, {
    BookRequestGuard? requestGuard,
  }) async {
    final rules = source.legado!.rules;
    if (!rules.keys.any((key) => key.startsWith('info'))) return book;
    final request = _stored(source, book.uri, book.request);
    final document = await _fetch(
      source,
      request,
      token,
      requestGuard: requestGuard,
    );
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
    );
    final details = result.books.firstOrNull;
    return details == null
        ? book
        : book.withDetails(
            details,
            canRename:
                source.kind == BookKind.text && source.format == BookFormat.html
                ? source.legado!.chapterFields['infoCanRename'] == '1'
                : null,
          );
  }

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
    final navigation = book != null && source.legado!.readsNavigation
        ? scriptMemory?.call(source, book)?.navigation(book, chapter)
        : null;
    Uri? permitted(Uri? address) =>
        address != null && allowPage?.call(source, address) == true
        ? address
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
    Document? firstPage;
    var variables = chapter.variables;
    while (true) {
      final page = pages.begin(next.resourceKey);
      Future<Document> load() => separate
          ? _fetchChapter(source, next.uri, token, requestGuard)
          : _fetch(
              source,
              next,
              token,
              requestGuard: requestGuard,
              chapterPage: true,
            );
      final document = page > 1 && next.form == null && next.json == null
          ? await retryBookPage(token, load)
          : await load();
      pages.received(next.uri, document);
      if (document.contentType?.toLowerCase().startsWith('image/') == true) {
        throw const FormatException('章节仅提供图片，文本阅读器无法打开');
      }
      final result = await _run(
        LegadoJob(
          source,
          document.uri,
          LegadoOperation.content,
          tocUri: permitted(navigation?.toc),
          nextUri: permitted(navigation?.next),
          keepImages: keepImages,
          getNextPage: !indexed,
          variables: variables,
          input: document.legadoText,
          page: page,
          book: book,
          chapter: chapter,
        ),
        token,
        requestGuard: requestGuard,
      );
      variables = result.variables;
      if (result.content.isEmpty) {
        throw const FormatException('Legado 规则未提取到正文');
      }
      if (page == 1) {
        if (onContentTitle != null &&
            source.legado!.chapterFields['contentTitle']?.isNotEmpty == true) {
          firstPage = document;
        }
        deferredCleanup =
            result.links.isNotEmpty &&
            (source.legado!.rules['replaceContent'] ?? '').isNotEmpty;
      }
      illustrations.addAll(result.illustrations);
      if (illustrations.length > BookResourceLimits.chapterImages) {
        throw const FormatException('章节插图数量超过限制');
      }
      pages.append(result.content);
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
          pages.hasPending &&
          source.kind == BookKind.text &&
          legadoScriptMarker.hasMatch(
            source.legado!.rules['nextContent'] ?? '',
          )) {
        indexed = true;
      }
      next = more;
    }
    // Legado applies the optional title rule to page one after joining and
    // cleaning the whole chapter. A failed later page must never rename it.
    Future<String> finish(String body) async {
      token.check();
      if (keepImages && illustrations.isNotEmpty) {
        body = LegadoIllustrations.finish(
          source,
          body,
          illustrations,
          onSegments,
        );
      }
      final first = firstPage;
      if (first == null || onContentTitle == null) return body;
      final title = await _run(
        LegadoJob(
          source,
          first.uri,
          LegadoOperation.contentTitle,
          tocUri: permitted(navigation?.toc),
          nextUri: permitted(navigation?.next),
          variables: variables,
          input: first.legadoText,
          book: book,
          chapter: chapter,
        ),
        token,
        requestGuard: requestGuard,
      );
      token.check();
      if (title.content.isNotEmpty) onContentTitle(title.content);
      return body;
    }

    if (!deferredCleanup) return finish(pages.text);
    final cleaned = await _run(
      LegadoJob(
        source,
        chapter.uri,
        LegadoOperation.cleanContent,
        tocUri: permitted(navigation?.toc),
        nextUri: permitted(navigation?.next),
        keepImages: keepImages,
        variables: variables,
        input: pages.text,
        book: book,
        chapter: chapter,
      ),
      token,
      requestGuard: requestGuard,
    );
    if (cleaned.content.isEmpty) throw const FormatException('净化后章节正文为空');
    return finish(cleaned.content);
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
                needsLegadoExpression(address)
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
    final state = await _LegadoState.open(
      this,
      job,
      token,
      allowDiscoveryNetworkExpansion,
    );
    final documents = <String, String>{
      if (state.variable != null) '\x00source': state.variable!,
    };
    final rendered = <Uri, Document>{};
    final batch = LegadoAjaxBatch();
    final replayIds = <String>[];
    bool cipherApproved() =>
        job.source.legado!.usesRuleCipher &&
        allowPage?.call(job.source, job.source.endpoint) == true;
    for (var attempt = 0; ; attempt++) {
      try {
        final allowed = cipherApproved();
        final page = await runLegadoJob(
          job.withDocuments(documents),
          token,
          allowRuleCipher: allowed,
          replayIds: replayIds,
          onSourceUpdate: (value) => state.update = value,
          cache: state.frame,
          onCacheUpdate: (value) => state.result = value,
        );
        if (allowed && !cipherApproved()) throw const RequestCancelled();
        await state.publish();
        return page;
      } on LegadoNeedsDocument catch (pending) {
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
            approved: step
                ? (target) =>
                      target.scheme == 'https' &&
                      target.origin == job.source.endpoint.origin &&
                      allowPage?.call(job.source, target) == true
                : approved,
            guard: requestGuard,
            fetch: (request, budget, active) => _fetch(
              job.source,
              request,
              active,
              maxBytes: budget,
              requestGuard: requestGuard,
              allowRedirects: false,
              checkBatch: true,
            ),
          );
          continue;
        }
        final request =
            session?.parse(pending.address, job.query, job.page) ??
            LegadoRequest.parse(
              job.source,
              job.uri,
              pending.address,
              key: job.query,
              page: job.page,
            );
        final probe = switch (pending.mode) {
          'head' => DocumentProbe.head,
          'get' when approved(request.uri) => DocumentProbe.get,
          _ => null,
        };
        if (probe != null && !approved(request.uri)) {
          throw const FormatException('请在书源管理中确认脚本读取本站响应信息');
        }
        if ((session == null ||
                pending.mode == 'head' ||
                pending.mode == 'get') &&
            (request.form != null || request.json != null)) {
          throw const FormatException('Legado 脚本辅助请求不支持提交表单');
        }
        Future<Document> fetch(BookSource site) => _fetch(
          site,
          request,
          token,
          requestGuard: requestGuard,
          search: session,
          probe: probe,
          inspectSearchPost:
              pending.mode == 'connect' &&
              session != null &&
              identical(site, job.source) &&
              job.source.legado!.scriptedSearchPost &&
              approved(request.uri),
          allowRedirects:
              job.operation != LegadoOperation.downloads &&
              identical(site, job.source),
        );
        final response = session == null
            ? await fetch(job.source)
            : await session.load(request, fetch, helper: true, probe: probe);
        token.check();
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
    LegadoSearchSession? search,
    bool inspectSearchPost = false,
    bool checkBatch = false,
    DocumentProbe? probe,
    BookRequestGuard? requestGuard,
  }) async {
    final owner = search?.source ?? source;
    // A reviewed search alone does not authorize the reading origin. This
    // guard also covers retries, discovery, direct links and chapter fetches.
    void requireReadingSite(Uri target) {
      if (owner.legado?.separateReading == true &&
          identical(owner, source) &&
          allowPage?.call(owner, target) != true) {
        throw const FormatException('请在书源管理中确认阅读站点');
      }
    }

    requireReadingSite(request.uri);
    if (owner.legado?.concurrentRate != null) {
      await waitForLegadoRate(network, owner, token);
      token.check();
      if (search != null &&
          (!identical(owner, source) || owner.needsSearchReview)) {
        search.authorize?.call(source);
      }
    }
    if ((probe != null || inspectSearchPost || checkBatch) &&
        allowPage?.call(owner, request.uri) != true) {
      throw const RequestCancelled();
    }
    final document = await _requestDocument(
      source,
      request,
      token,
      maxBytes: maxBytes,
      allowRedirects: allowRedirects,
      media: media,
      requestGuard:
          owner.legado?.separateReading == true && identical(owner, source)
          ? (target, reference) {
              requireReadingSite(target);
              requestGuard?.call(target, reference);
            }
          : requestGuard,
      probe: probe,
      captureRedirect: inspectSearchPost,
    );
    requireReadingSite(document.uri);
    if (probe != null) return document;
    if (inspectSearchPost && search != null && document.statusCode != 200) {
      token.check();
      search.authorize?.call(source);
      final target = legadoResponseLocation(
        source,
        document,
        (uri) => allowPage?.call(source, uri) == true,
      );
      if (target == null) throw const FormatException('搜索结果跳转地址不可用');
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
          requestGuard: requestGuard,
          maxBytes: maxBytes,
        ),
        helper: true,
      );
      token.check();
      search.authorize?.call(source);
      if (allowPage?.call(source, result.uri) != true) {
        throw const RequestCancelled();
      }
      return result;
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
      contentScript: chapterPage ? source.legado!.rules['contentWebJs'] : null,
      allowed: allowed,
      requestGuard: requestGuard,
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
  }) {
    final uri = source.requestTarget(request.uri, media: media);
    requestGuard?.call(uri, request.targetKey);
    final sameOrigin =
        HeaderPolicy.origin(source.endpoint) == HeaderPolicy.origin(uri);
    final headers = sameOrigin ? request.headers : const <String, String>{};
    if (!sameOrigin && (request.json != null || request.form != null)) {
      throw const FormatException('Legado POST 仅支持来源同源地址');
    }
    if (request.json case final Map<String, Object?> body) {
      return network.postJson(
        uri,
        body,
        headers: headers,
        captureRedirect: captureRedirect,
        maxBytes: maxBytes,
        cancellation: token,
      );
    }
    if (request.form case final Map<String, String> body) {
      return network.postForm(
        uri,
        body,
        headers: headers,
        captureRedirect: captureRedirect,
        maxBytes: maxBytes,
        cancellation: token,
        encoding: request.encoding,
      );
    }
    return network.get(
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

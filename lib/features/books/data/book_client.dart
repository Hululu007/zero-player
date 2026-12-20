import '../../settings/domain/book_parallelism.dart';
import 'dart:convert';
import 'dart:isolate';

import 'package:enough_convert/gbk.dart';
import 'package:html/dom.dart' as dom show Document, Element;
import 'package:xml/xml.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../../../core/network/document_encoding.dart';
import '../../../core/network/header_policy.dart';
import '../../supervision/domain/supervision_rules.dart' show ContentBlocked;
import '../domain/book.dart';
import '../domain/book_catalog_rules.dart';
import '../domain/book_search.dart';
import '../domain/legado_source.dart';
import 'book_chapter_pages.dart';
import 'book_download_retry.dart';
import 'book_html.dart';
import 'book_mixed_content.dart';
import 'book_manga_website.dart';
import 'book_request_guard.dart';
import 'book_request_limits.dart';
import 'book_resource_limits.dart';
import 'book_txt_volumes.dart';
import 'bookan_audio_client.dart';
import 'lit2go_audio_client.dart';
import 'legado/legado_client.dart';
import 'legado/legado_memory.dart';
import 'legado/legado_rate.dart';
import 'legado/legado_css.dart';
import 'shuyin_audio_client.dart';
import 'ximalaya_audio_client.dart';

part 'book_native_catalog.dart';

List<Uri> parseBookImageAddresses(BookSource source, Uri base, String body) {
  if (!body.trimLeft().startsWith('[')) return const [];
  final Object? parsed;
  try {
    parsed = jsonDecode(body);
  } on FormatException {
    return const [];
  }
  if (parsed is! List ||
      parsed.isEmpty ||
      parsed.length > 100 ||
      parsed.any(
        (item) =>
            item is! String ||
            !(item.startsWith('https://') ||
                item.startsWith('http://') ||
                item.startsWith('//') ||
                item.startsWith('/')),
      )) {
    return const [];
  }
  final images = <Uri>[];
  for (final item in parsed.cast<String>()) {
    try {
      images.add(source.resolve(base, item, media: true));
    } on FormatException {
      return const [];
    }
  }
  return images;
}

List<Uri> extractBookChapterImages(
  BookSource source,
  Uri base,
  String html,
  String rule,
) {
  final selector = bookImageSelector(rule);
  final document = parseBookHtml(html);
  final images = <Uri>{};
  for (final element in bookElements(document, selector)) {
    final nodes = element.localName == 'img'
        ? [element]
        : element.querySelectorAll('img');
    for (final node in nodes) {
      final address =
          node.attributes['data-src'] ??
          node.attributes['data-original'] ??
          node.attributes['src'];
      if (address == null || address.isEmpty) continue;
      try {
        images.add(source.resolve(base, address, media: true));
      } on FormatException {
        // Ignore an undeclared image host without expanding network access.
      }
      if (images.length > BookResourceLimits.chapterImages) {
        throw const FormatException('章节图片数量超过限制，未完整获取');
      }
    }
  }
  return images.toList();
}

final class BookClient {
  const BookClient(
    this.network, {
    this.onTextDownload,
    this.parallelismProvider,
    this.allowLegadoPage,
    this.allowLegadoChapter,
    this.scriptMemory,
    this.siteCookies,
    this.readingApproval,
    this.bookLocation,
  });
  final LegadoSourceMemory? Function(BookSource, Book?)? scriptMemory;
  final LegadoCookiesFor? siteCookies;
  final LegadoReadingApproval? readingApproval;
  final Uri? Function(BookSource, Book)? bookLocation;
  final bool Function(BookSource, Uri)? allowLegadoPage, allowLegadoChapter;
  final BookParallelism Function()? parallelismProvider;
  BookParallelism get _limits =>
      parallelismProvider?.call() ?? const BookParallelism();
  final void Function(BookSource, Book, List<Uri>)? onTextDownload;

  void _rememberTextDownload(
    BookSource source,
    Book book,
    Uri base,
    dom.Document document,
  ) {
    if (onTextDownload == null || book.kind != BookKind.text) return;
    final volumes = advertisedVolumeIndex(source, book, base, document);
    if (volumes != null) {
      onTextDownload!(source, book, [volumes]);
      return;
    }
    Uri? address;
    try {
      final rule =
          source.legado?.rules['downloadUrls'] ?? source.rules['downloadTxt'];
      final raw = rule == null
          ? document
                .querySelectorAll('a[download][href]')
                .map((node) => node.attributes['href']!)
                .where(
                  (href) =>
                      Uri.tryParse(href)?.path.toLowerCase().endsWith('.txt') ==
                      true,
                )
                .toSet()
                .singleOrNull
          : staticBookDownloadHref(document, rule);
      if (raw != null && raw.isNotEmpty && !raw.contains('\n')) {
        final target = source.resolve(base, raw);
        if (target.origin == book.uri.origin &&
            target.fragment.isEmpty &&
            target != book.uri) {
          address = target;
        }
      }
    } on FormatException {
      // Invalid optional download links never invalidate the chapter list.
    }
    onTextDownload!(source, book, [?address]);
  }

  final DocumentClient network;
  LegadoBookClient get _legado => LegadoBookClient(
    network,
    allowPage: allowLegadoPage,
    allowChapter: allowLegadoChapter,
    scriptMemory: scriptMemory,
    siteCookies: siteCookies,
    readingApproval: readingApproval,
    bookLocation: bookLocation,
  );
  ShuYinAudioClient get _shuyin => ShuYinAudioClient(network);
  BookanAudioClient get _bookan => BookanAudioClient(network);
  XimalayaAudioClient get _ximalaya => XimalayaAudioClient(
    network,
    featuredConcurrency: _limits[BookPool.audioFeatured],
  );
  Lit2GoAudioClient get _lit2go => Lit2GoAudioClient(network);

  Future<Map<String, String>> legadoBatch(
    BookSource source,
    Book book,
    List<BookChapter> items,
    CancellationToken token, {
    required BookRequestGuard requestGuard,
  }) {
    _requireNovelSource(source);
    return _legado.contentBatch(
      source,
      book,
      items,
      token,
      requestGuard: requestGuard,
    );
  }

  Future<Book> details(
    BookSource source,
    Book book,
    CancellationToken token, {
    BookRequestGuard? requestGuard,
    void Function(LegadoDetailPage)? onLegadoPage,
    LegadoDetailPage? searchPage,
    LegadoBookLookup? lookup,
  }) async {
    _requireNovelSource(source);
    if (source.format == BookFormat.shuyin) {
      return _shuyin.details(source, book, token);
    }
    if (source.format == BookFormat.bookan) return book;
    if (source.format == BookFormat.ximalaya) return book;
    if (source.format == BookFormat.lit2go) return book;
    if (source.format != BookFormat.html) return book;
    if (source.legado != null) {
      return _legado.details(
        source,
        book,
        token,
        requestGuard: requestGuard,
        onPage: onLegadoPage,
        searchPage: searchPage,
        lookup: lookup,
      );
    }
    if (!source.rules.keys.any((key) => key.startsWith('info'))) return book;
    final response = await fetch(
      source,
      book.uri,
      token,
      requestGuard: requestGuard,
    );
    token.check();
    final document = parseBookHtml(response.text);
    String info(String key, [int limit = 160]) =>
        bookLabel(bookField(document, source.rules[key] ?? ''), limit);
    return book.withDetails(
      Book(
        book.sourceId,
        book.kind,
        book.title,
        '',
        book.uri,
        description: info('infoDescription', 4000),
        category: info('infoCategory'),
        wordCount: info('infoWordCount'),
        latestChapter: info('infoLatest'),
        updatedLabel: info(
          'infoUpdated',
        ).replaceFirst(RegExp(r'^更新时间[:：]\s*'), ''),
      ),
    );
  }

  bool _hasLegadoRules(BookSource source) =>
      source.legado != null &&
      (source.format != BookFormat.feed ||
          (source.legado!.rules['articles'] ?? '').isNotEmpty);

  Future<List<LegadoCategory>> categories(
    BookSource source,
    CancellationToken token, {
    bool Function(LegadoCategory)? allowCategory,
    void Function(LegadoCategory)? onDenied,
    bool allowDiscoveryNetworkExpansion = true,
  }) => _hasLegadoRules(source) || source.isLegadoTextFeed
      ? _legado.categories(
          source,
          token,
          allowCategory: allowCategory,
          onDenied: onDenied,
          allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
        )
      : source.format == BookFormat.shuyin
      ? _shuyin.categories(source, token)
      : source.format == BookFormat.bookan
      ? Future.value(BookanAudioClient.categories)
      : source.format == BookFormat.ximalaya
      ? Future.value(XimalayaAudioClient.categories(source))
      : source.format == BookFormat.lit2go
      ? Future.value(Lit2GoAudioClient.categories)
      : Future.value(source.discoveryCategories);

  Future<Document> fetch(
    BookSource source,
    Uri uri,
    CancellationToken token, {
    bool media = false,
    int maxBytes = 2 * 1024 * 1024,
    bool txtVolume = false,
    void Function(int received)? onBytes,
    bool allowRedirects = true,
    BookRequestGuard? requestGuard,
  }) async {
    if (source.legado?.concurrentRate != null) {
      await waitForLegadoRate(network, source, token);
      token.check();
    }
    final headers =
        source.kind == BookKind.text &&
            source.legado != null &&
            uri.origin == source.endpoint.origin
        ? await _legado.publicHeaders(source, uri, token)
        : const <String, String>{};
    return BookRequestLimits.of(network).request(source, token, () {
      requestGuard?.call(uri, null);
      return network.get(
        uri,
        retryRateLimit: source.kind != BookKind.text,
        headers: {
          ...headers,
          ...mangaWebsiteHeaders(source, uri, media: media),
        },
        cancellation: token,
        maxBytes: maxBytes,
        onBytes: onBytes,
        // Some TXT hosts pause between bursts and average only 4 KiB/s.
        // Keep the normal connection deadline, and bound both idle and total time.
        bodyIdleTimeout: txtVolume ? const Duration(seconds: 75) : null,
        networkTimeout: txtVolume
            ? const Duration(minutes: 75)
            : Duration(seconds: media ? 90 : 12),
        validateTarget: (target) {
          source.requestTarget(target, media: media);
          requestGuard?.call(target, null);
        },
        mapRedirect: allowRedirects
            ? null
            : (_) => throw const FormatException('成人过滤期间不跟随发现页面重定向'),
      );
    }, retryGet: !txtVolume);
  }

  Future<BookDiscoveryPage> discover(
    BookSource source,
    CancellationToken token, {
    LegadoCategory? category,
    int page = 1,
    String? cursor,
    Map<String, String>? legadoPageVariables,
    bool allowDiscoveryNetworkExpansion = true,
  }) async {
    _requireNovelSource(source);
    if (source.format == BookFormat.shuyin) {
      return _shuyin.discover(source, token, category: category, page: page);
    }
    if (source.format == BookFormat.bookan) {
      return _bookan.discover(
        source,
        token,
        category: category,
        page: page,
        allowRedirects: allowDiscoveryNetworkExpansion,
      );
    }
    if (source.format == BookFormat.ximalaya) {
      return _ximalaya.discover(
        source,
        token,
        category: category,
        page: page,
        allowRedirects: allowDiscoveryNetworkExpansion,
      );
    }
    if (source.format == BookFormat.lit2go) {
      return _lit2go.discover(
        source,
        token,
        page: page,
        allowRedirects: allowDiscoveryNetworkExpansion,
      );
    }
    if (_hasLegadoRules(source) && source.format == BookFormat.html) {
      return _legado.discover(
        source,
        token,
        category: category,
        page: page,
        cursor: cursor,
        pageVariables: legadoPageVariables,
        allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
      );
    }
    if (source.format == BookFormat.featured &&
        source.rules['catalogSearch'] == 'true') {
      final books = await _mappedFeatured(
        source,
        category,
        token,
        allowRedirects: allowDiscoveryNetworkExpansion,
      );
      return (books: books, next: null);
    }
    if (source.format != BookFormat.html) {
      return (
        books: await books(
          source,
          '',
          token,
          category: category,
          allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
        ),
        next: null,
      );
    }
    final path =
        cursor ??
        category?.address ??
        source.discoveryCategories.firstOrNull?.address ??
        source.discover;
    if (path.isEmpty) return (books: <Book>[], next: null);
    final target = source.resolve(source.endpoint, path);
    final response = await fetch(
      source,
      target,
      token,
      allowRedirects: allowDiscoveryNetworkExpansion,
    );
    return _parseHtmlBooks(source, response, token, discovery: true);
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
    _requireNovelSource(source);
    if (source.format == BookFormat.shuyin) {
      return _shuyin.books(source, query, token, page: page);
    }
    if (source.format == BookFormat.bookan) {
      return _bookan.books(source, query, token, page: page);
    }
    if (source.format == BookFormat.ximalaya) {
      return _ximalaya.books(source, query, token, page: page);
    }
    if (source.format == BookFormat.lit2go) {
      return _lit2go.books(source, query, token, page: page);
    }
    if (query.isEmpty &&
        bookAddress == null &&
        source.format == BookFormat.html) {
      return (await discover(
        source,
        token,
        category: category,
        page: page,
        allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
      )).books;
    }
    if (_hasLegadoRules(source)) {
      return _legado.books(
        source,
        query,
        token,
        category: category,
        page: page,
        bookAddress: bookAddress,
        authorizeScriptSearch: authorizeScriptSearch,
        onSearchPage: onSearchPage,
        allowSearchResult: allowSearchResult,
        allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
      );
    }
    if (bookAddress != null) return [];
    if (source.format == BookFormat.featured) {
      final hasCatalog = source.rules['catalogSearch'] == 'true';
      final listing = hasCatalog
          ? await _mappedFeatured(
              source,
              category,
              token,
              allowRedirects: allowDiscoveryNetworkExpansion,
            )
          : source.featured;
      if (query.trim().isEmpty) return listing;
      final match = BookSearchQuery(query, BookSearchField.all);
      return listing.where((book) => match.rank(book) != null).toList();
    }
    if (source.format == BookFormat.feed) {
      final feed = await _feed(
        source,
        token,
        category: category,
        allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
      );
      final book = feed.$1;
      final text = bookIdentity(
        '${book.title} ${book.author} ${book.description}',
      );
      final key = bookIdentity(query);
      return key.isEmpty ||
              text.contains(key) ||
              feed.$2.any(
                (chapter) => bookIdentity(chapter.title).contains(key),
              )
          ? [book]
          : [];
    }
    if (source.search.isEmpty && source.rules['catalogSearch'] == 'true') {
      final listing = await discover(
        source,
        token,
        category: category,
        page: page,
        allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
      );
      final match = BookSearchQuery(query, BookSearchField.all);
      return listing.books.where((book) => match.rank(book) != null).toList();
    }
    return _searchHtmlBooks(source, query, token, page);
  }

  Future<List<Book>> _searchHtmlBooks(
    BookSource source,
    String query,
    CancellationToken token,
    int page,
  ) async {
    final discovery = query.isEmpty;
    final path = discovery
        ? source.discover
        : source.search
              .replaceAll('{page}', '$page')
              .replaceAll('{key}', _encodeQuery(source, query));
    if (path.isEmpty) return [];
    final target = source.resolve(source.endpoint, path);
    final response = discovery || source.searchForm.isEmpty
        ? await fetch(source, target, token)
        : await BookRequestLimits.of(network).request(
            source,
            token,
            () => network.postForm(
              target,
              {
                for (final entry in source.searchForm.entries)
                  entry.key: entry.value
                      .replaceAll('{page}', '$page')
                      .replaceAll('{key}', query),
              },
              cancellation: token,
              encoding: source.searchCharset == 'utf-8' ? utf8 : gbk,
            ),
          );
    return (await _parseHtmlBooks(
      source,
      response,
      token,
      discovery: discovery,
    )).books;
  }

  Future<BookDiscoveryPage> _parseHtmlBooks(
    BookSource source,
    Document response,
    CancellationToken token, {
    required bool discovery,
  }) async {
    token.check();
    final text = response.text;
    final uri = response.uri;
    final mapping = source.jsonCatalog[discovery ? 'discover' : 'search'];
    final parsed = await Isolate.run(
      () => mapping == null
          ? _htmlBooks(source, uri, text, discovery)
          : _jsonBooks(source, uri, text, mapping),
    );
    token.check();
    return parsed;
  }

  static BookDiscoveryPage _jsonBooks(
    BookSource source,
    Uri base,
    String text,
    BookCatalogRules mapping,
  ) {
    final payload = jsonDecode(text);
    final rows = mapping.read(payload, 'list');
    if (rows is! List) throw const FormatException('JSON 书目列表无效');
    final books = <Uri, Book>{};
    for (final row in rows.take(5000)) {
      final title = bookLabel(mapping.read(row, 'title'));
      final link = mapping.read(row, 'url');
      if (title.isEmpty || link is! String || link.trim().isEmpty) continue;
      try {
        final uri = source.resolve(base, link);
        books.putIfAbsent(
          uri,
          () => Book(
            source.id,
            source.kind,
            title,
            bookLabel(mapping.read(row, 'author')),
            uri,
            description: bookLabel(mapping.read(row, 'description'), 600),
            cover: bookCoverAddress(
              base,
              '${mapping.read(row, 'cover') ?? ''}',
            ),
          ),
        );
      } on FormatException {
        continue;
      }
    }
    final next = mapping.read(payload, 'next');
    final target = next is String && next.trim().isNotEmpty
        ? source.resolve(base, next)
        : null;
    return (
      books: books.values.toList(),
      next: target == base ? null : target?.toString(),
    );
  }

  Future<List<Book>> _mappedFeatured(
    BookSource source,
    LegadoCategory? category,
    CancellationToken token, {
    required bool allowRedirects,
  }) async {
    final defaultTarget = source.resolve(source.endpoint, source.discover);
    final target = source.resolve(
      source.endpoint,
      category?.address ?? source.discover,
    );
    try {
      final response = await fetch(
        source,
        target,
        token,
        allowRedirects: allowRedirects,
      );
      final listing = await _parseHtmlBooks(
        source,
        response,
        token,
        discovery: true,
      );
      return [
        if (target == defaultTarget) ...source.featured,
        ...listing.books.where(
          (book) =>
              target != defaultTarget ||
              !source.featured.any((featured) => featured.uri == book.uri),
        ),
      ];
    } on RemoteFailure catch (error) {
      token.check();
      if (target != defaultTarget || error.kind == FailureKind.cancelled) {
        rethrow;
      }
      return source.featured;
    }
  }

  static BookDiscoveryPage _htmlBooks(
    BookSource source,
    Uri base,
    String text,
    bool discovery,
  ) {
    final document = parseBookHtml(text, keepNavigation: true);
    String rule(String key) {
      final discoverKey = 'discover${key[0].toUpperCase()}${key.substring(1)}';
      return (discovery ? source.rules[discoverKey] : null) ??
          source.rules[key] ??
          '';
    }

    final results = <Uri, Book>{};
    final heading = discovery ? source.rules['discoverAuthorHeading'] : null;
    final list = rule('list');
    final headings = heading == null
        ? const <dom.Element>{}
        : bookElements(document, heading).toSet();
    var author = '';
    final rows = heading == null
        ? bookElements(document, list)
        : bookElements(document, '$heading, $list');
    for (final row in rows) {
      if (headings.contains(row)) {
        author = bookLabel(plainBookText(row));
        continue;
      }
      final title = bookLabel(bookField(row, rule('title')));
      final link = bookField(row, rule('book'));
      if (title.isEmpty || link.isEmpty) continue;
      try {
        final uri = source.resolve(base, link);
        final cover = bookField(
          row,
          rule('cover').isEmpty ? 'img@src' : rule('cover'),
        );
        final category = bookLabel(bookField(row, rule('category')));
        results.putIfAbsent(
          uri,
          () => Book(
            source.id,
            source.kind,
            title,
            rule('author').isEmpty
                ? author
                : bookLabel(
                    bookField(
                      row,
                      rule('author'),
                    ).replaceFirst(RegExp(r'^作者[:：]\s*'), ''),
                  ),
            uri,
            description: bookLabel(bookField(row, rule('description')), 600),
            cover: bookCoverAddress(base, cover),
            category: category,
            wordCount: bookLabel(
              bookField(
                row,
                rule('wordCount'),
              ).replaceFirst(RegExp(r'^字数[:：]\s*'), ''),
            ),
            latestChapter: bookLabel(bookField(row, rule('latest'))),
            updatedLabel: bookLabel(bookField(row, rule('updated'))),
            rankLabel: bookLabel(bookField(row, rule('rank'))),
          ),
        );
      } on FormatException {
        continue;
      }
    }
    final next = discovery
        ? bookField(document, source.rules['nextDiscover'] ?? '')
        : '';
    final target = next.isEmpty ? null : source.resolve(base, next);
    return (
      books: results.values.toList(),
      next: target == base ? null : target?.toString(),
    );
  }

  Future<List<BookChapter>> chapters(
    BookSource source,
    Book book,
    CancellationToken token, {
    BookRequestGuard? requestGuard,
    LegadoDetailPage? detailPage,
    LegadoBookLookup? lookup,
    void Function(LegadoCatalogPages)? onCatalogPages,
    bool resolveDownloads = false,
  }) async {
    _requireNovelSource(source);
    if (source.format == BookFormat.shuyin) {
      return _shuyin.chapters(source, book, token);
    }
    if (source.format == BookFormat.bookan) {
      return _bookan.chapters(source, book, token);
    }
    if (source.format == BookFormat.ximalaya) {
      return _ximalaya.chapters(source, book, token);
    }
    if (source.format == BookFormat.lit2go) {
      return _lit2go.chapters(source, book, token);
    }
    if (_hasLegadoRules(source)) {
      return _legado.chapters(
        source,
        book,
        token,
        requestGuard: requestGuard,
        detailPage: detailPage,
        lookup: lookup,
        onCatalogPages: onCatalogPages,
        pageConcurrency: _limits[BookOperation.catalog.forKind(book.kind)],
        onDetail: onTextDownload == null || book.kind != BookKind.text
            ? null
            : (document) async {
                final html = document.text;
                if (bookVolumeIndex(book) != null ||
                    (!source.hasLegadoDownloads &&
                        html.contains('.txt') &&
                        html.contains('download'))) {
                  _rememberTextDownload(
                    source,
                    book,
                    document.uri,
                    parseBookHtml(html, keepNavigation: true),
                  );
                  return;
                }
                onTextDownload!(source, book, const []);
                if (!source.hasLegadoDownloads || !resolveDownloads) return;
                try {
                  final links = await _legado.downloadLinks(
                    source,
                    book,
                    document,
                    token,
                    requestGuard: requestGuard,
                  );
                  onTextDownload!(source, book, links);
                } on ContentBlocked {
                  rethrow;
                } on RemoteFailure catch (error) {
                  if (error.status == 429 ||
                      error.status == 403 ||
                      error.retryAfter != null) {
                    rethrow;
                  }
                  token.check();
                } on FormatException {
                  // Optional file rules must not discard a valid catalogue.
                  token.check();
                }
              },
      );
    }
    if (source.format == BookFormat.feed) {
      return (await _feed(
        source,
        token,
        book: book,
        requestGuard: requestGuard,
      )).$2;
    }
    return _nativeChapters(source, book, token, requestGuard);
  }

  Future<String> text(
    BookSource source,
    BookChapter chapter,
    CancellationToken token, {
    Book? book,
    void Function(List<BookChapterSegment>)? onSegments,
    LegadoCatalogPages? catalogPages,
    void Function(String)? onContentTitle,
    BookRequestGuard? requestGuard,
  }) async {
    if (_hasLegadoRules(source)) {
      return _legado.text(
        source,
        chapter,
        token,
        book: book,
        catalogPages: catalogPages,
        onContentTitle: onContentTitle,
        onSegments: onSegments,
        requestGuard: requestGuard,
      );
    }
    if (source.format == BookFormat.feed) {
      if (chapter.body.isNotEmpty) return chapter.body;
      final feed = await _feed(
        source,
        token,
        book: book,
        requestGuard: requestGuard,
      );
      final body = feed.$2.where((c) => c.id == chapter.id).firstOrNull?.body;
      if (body == null || body.isEmpty) {
        throw const FormatException('订阅未提供该篇正文');
      }
      return body;
    }
    final pages = BookChapterPages<Uri>();
    final pagination = source.rules['nextContent'] ?? '';
    final mixed = <BookChapterSegment>[];
    var next = chapter.uri;
    while (true) {
      final page = pages.begin(next.toString());
      Future<Document> load() =>
          fetch(source, next, token, requestGuard: requestGuard);
      final response = page == 1
          ? await load()
          : await retryBookPage(token, load);
      pages.received(next, response);
      if (response.contentType?.toLowerCase().startsWith('image/') == true) {
        throw const FormatException('章节仅提供图片，文本阅读器无法打开');
      }
      final document = pagination.isEmpty
          ? parseBookHtml(response.text)
          : chapterNavigation(response.text);
      final links = bookChapterLinks(document, pagination);
      if (pagination.isNotEmpty) {
        for (final node in document.querySelectorAll('form, nav')) {
          node.remove();
        }
      }
      final body = bookField(document, source.rules['content']!, long: true);
      if (source.endpoint.host == 'www.twxs.com.tw' &&
          (body.startsWith('轉碼失敗') || body.startsWith('转码失败'))) {
        throw const FormatException('站方转码失败，未返回章节正文');
      }
      if (body.isEmpty) {
        final selector = source.rules['content']!.replaceFirst(
          RegExp(r'@(?:text|html)$'),
          '',
        );
        final imageOnly = bookElements(document, selector).any(
          (node) =>
              node.localName == 'img' || node.querySelector('img') != null,
        );
        throw FormatException(imageOnly ? '章节仅提供图片，文本阅读器无法打开' : '来源未返回章节正文');
      }
      pages.append(body);
      if (onSegments != null) {
        try {
          mixed.addAll(
            extractBookChapterSegments(
              source,
              response.uri,
              document,
              source.rules['content']!,
            ),
          );
        } on BookChapterPageException {
          rethrow;
        } on FormatException {
          // Unsupported mixed layout must not hide valid text.
        }
      }
      final more = pages.next(
        links
            .map((link) => source.resolve(response.uri, link))
            .takeWhile(
              (uri) =>
                  chapter.nextChapterId == null ||
                  BookChapter('', uri).id != chapter.nextChapterId,
            ),
        (uri) => uri.toString(),
      );
      if (more == null) break;
      next = more;
    }
    if (mixed.any((part) => part is BookImageSegment)) onSegments?.call(mixed);
    return pages.text;
  }

  /// Static image chapters. Every media address is resolved through the
  /// source's declared host policy before it reaches the reader.
  Future<List<Uri>> chapterImages(
    BookSource source,
    BookChapter chapter,
    CancellationToken token, {
    Book? book,
    BookRequestGuard? requestGuard,
    void Function(Uri, Document)? onImageResponse,
  }) async {
    if (source.kind == BookKind.audio) return const [];
    if (isBookImageAddress(chapter.uri)) {
      final uri = source.requestTarget(chapter.uri, media: true);
      requestGuard?.call(uri, chapter.request);
      return [uri];
    }
    if (source.legado != null) {
      return _legado.images(
        source,
        chapter,
        token,
        book: book,
        requestGuard: requestGuard,
        onImageResponse: onImageResponse,
      );
    }
    if (isMangaWebsite(source)) {
      return MangaWebsite(
        network,
        concurrency: _limits[BookPool.imageLinks],
      ).chapterImages(source, chapter, token, requestGuard);
    }
    final images = <Uri>{};
    final visited = <Uri>{};
    var next = chapter.uri;
    for (var page = 1; page <= 10 && visited.add(next); page++) {
      final response = await fetch(
        source,
        next,
        token,
        maxBytes: BookResourceLimits.imageBytes,
        requestGuard: requestGuard,
      );
      token.check();
      final responseIsImage =
          response.contentType?.toLowerCase().startsWith('image/') == true;
      final found = responseIsImage
          ? [source.requestTarget(response.uri, media: true)]
          : extractBookChapterImages(
              source,
              response.uri,
              response.text,
              source.rules['content'] ?? 'img',
            );
      if (found.isEmpty) throw const FormatException('章节分页未返回可阅读的图片');
      for (final image in found) {
        requestGuard?.call(image, null);
        images.add(image);
        if (images.length > BookResourceLimits.chapterImages) {
          throw const FormatException('章节图片数量超过限制，未完整获取');
        }
      }
      if (responseIsImage) {
        onImageResponse?.call(found.single, response);
        break;
      }
      visited.add(response.uri);
      final more = bookField(
        parseBookHtml(response.text, keepNavigation: true),
        source.rules['nextContent'] ?? '',
      );
      if (more.isEmpty) break;
      next = source.resolve(response.uri, more);
      if (page == 10 && !visited.contains(next)) {
        throw const FormatException('章节分页超过限制，图片未完整获取');
      }
    }
    return images.toList();
  }

  Future<Document> fetchChapterImage(
    BookSource source,
    Uri image,
    CancellationToken token, {
    BookChapter? chapter,
    required int maxBytes,
    BookRequestGuard? requestGuard,
  }) {
    if (chapter != null && image == chapter.uri && source.legado != null) {
      return _legado.imageDocument(
        source,
        chapter,
        token,
        maxBytes: maxBytes,
        requestGuard: requestGuard,
      );
    }
    return fetch(
      source,
      image,
      token,
      media: true,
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
    if (source.format == BookFormat.shuyin) {
      return _shuyin.audio(source, chapter, token);
    }
    if (source.format == BookFormat.bookan) {
      return _bookan.audio(source, chapter);
    }
    if (source.format == BookFormat.ximalaya) {
      return _ximalaya.audio(source, chapter, token);
    }
    if (source.format == BookFormat.lit2go) {
      return _lit2go.audio(source, chapter, token);
    }
    if (_hasLegadoRules(source)) {
      return _legado.audio(
        source,
        chapter,
        token,
        book: book,
        requestGuard: requestGuard,
      );
    }
    if (source.format == BookFormat.feed || source.directAudio) {
      final uri = source.resolve(
        source.endpoint,
        chapter.uri.toString(),
        media: true,
      );
      requestGuard?.call(uri, chapter.request);
      return uri;
    }
    final response = await fetch(
      source,
      chapter.uri,
      token,
      requestGuard: requestGuard,
    );
    final address = bookField(
      parseBookHtml(response.text),
      source.rules['content']!,
    );
    if (address.isEmpty) throw const FormatException('来源未提供直连音频');
    final uri = source.resolve(response.uri, address, media: true);
    requestGuard?.call(uri, null);
    return uri;
  }

  Future<(Uri, List<int>)> sampleAudio(
    BookSource source,
    BookChapter chapter,
    CancellationToken token, {
    Book? book,
    BookRequestGuard? requestGuard,
  }) async {
    final uri = await audio(
      source,
      chapter,
      token,
      book: book,
      requestGuard: requestGuard,
    );
    final payload = await network.http.open(
      uri,
      policy: HeaderPolicy({uri: const {}}),
      range: 'bytes=0-127',
      cancellation: token,
      validateTarget: (target) {
        source.requestTarget(target, media: true);
        requestGuard?.call(target, null);
      },
    );
    if (!{200, 206}.contains(payload.response.statusCode)) {
      await payload.body.take(0).drain<void>();
      throw const FormatException('音频地址请求失败');
    }
    return (
      payload.uri,
      await payload.body.expand((chunk) => chunk).take(64).toList(),
    );
  }

  Future<(Book, List<BookChapter>)> _feed(
    BookSource source,
    CancellationToken token, {
    Book? book,
    LegadoCategory? category,
    BookRequestGuard? requestGuard,
    bool allowDiscoveryNetworkExpansion = true,
  }) async {
    final selected = source.isLegadoTextFeed
        ? book ??
              await _legado.feedBook(
                source,
                token,
                category: category,
                requestGuard: requestGuard,
                allowDiscoveryNetworkExpansion: allowDiscoveryNetworkExpansion,
              )
        : null;
    final response = source.legado == null
        ? await fetch(
            source,
            source.endpoint,
            token,
            requestGuard: requestGuard,
          )
        : await _legado.feedDocument(
            source,
            token,
            selected: selected,
            requestGuard: requestGuard,
            allowRedirects:
                !source.isLegadoTextFeed || allowDiscoveryNetworkExpansion,
          );
    return _parseFeed(source, response, selected: selected);
  }

  (Book, List<BookChapter>) _parseFeed(
    BookSource source,
    Document response, {
    Book? selected,
  }) {
    final raw = response.text;
    if (RegExp(r'<!\s*(DOCTYPE|ENTITY)', caseSensitive: false).hasMatch(raw)) {
      throw const FormatException('订阅不能包含 XML 实体或文档类型声明');
    }
    final root = XmlDocument.parse(raw).rootElement;
    final atom = root.name.local == 'feed';
    final channel = atom ? root : root.getElement('channel');
    if (channel == null) throw const FormatException('地址没有返回 RSS 或 Atom');
    String field(XmlElement node, String key) =>
        node.childElements
            .where((e) => e.name.local == key)
            .firstOrNull
            ?.innerText ??
        '';
    final title = bookLabel(field(channel, 'title'));
    if (title.isEmpty) throw const FormatException('订阅缺少标题');
    final author = bookLabel(field(channel, 'author'));
    final book = Book(
      source.id,
      source.kind,
      title,
      author,
      selected?.uri ?? source.endpoint,
      request: selected?.request ?? '',
      variables: selected?.variables ?? const {},
      category: selected?.category ?? '',
      description: bookLabel(
        plainBookText(
          parseBookHtml(field(channel, atom ? 'subtitle' : 'description')),
        ),
        600,
      ),
    );
    final items = <Uri, BookChapter>{};
    for (final entry
        in channel.childElements
            .where((e) => e.name.local == (atom ? 'entry' : 'item'))
            .take(500)) {
      final name = bookLabel(field(entry, 'title'));
      if (name.isEmpty) continue;
      if (source.kind == BookKind.audio) {
        for (final element in entry.childElements.where(
          (e) =>
              e.name.local == 'enclosure' ||
              (e.name.local == 'link' && e.getAttribute('rel') == 'enclosure'),
        )) {
          final path = element.getAttribute(atom ? 'href' : 'url') ?? '';
          if (path.isEmpty) continue;
          try {
            final address = Uri.parse(path);
            // Some HTTPS publishers still advertise legacy HTTP enclosures.
            final secure = address.scheme == 'http' && !address.hasPort
                ? address.replace(scheme: 'https')
                : address;
            final uri = source.resolve(
              response.uri,
              secure.toString(),
              media: true,
            );
            items.putIfAbsent(uri, () => BookChapter(name, uri));
            break;
          } on FormatException {
            continue;
          }
        }
      } else if (source.kind == BookKind.comic) {
        final chapter = _comicFeedChapter(source, response.uri, entry, name);
        if (chapter != null) items.putIfAbsent(chapter.uri, () => chapter);
      } else {
        final rawBody = [
          field(entry, 'encoded'),
          field(entry, 'content'),
          field(entry, 'description'),
          field(entry, 'summary'),
        ].firstWhere((value) => value.trim().isNotEmpty, orElse: () => '');
        final body = plainBookText(parseBookHtml(rawBody));
        if (body.isEmpty) continue;
        final id = [
          field(entry, 'guid'),
          field(entry, 'id'),
          field(entry, 'link'),
          name,
        ].firstWhere((value) => value.trim().isNotEmpty);
        final uri = book.uri.replace(
          fragment: base64Url.encode(
            utf8.encode(id.length > 512 ? id.substring(0, 512) : id),
          ),
        );
        final published = atom
            ? field(entry, 'published')
            : field(entry, 'pubDate');
        items.putIfAbsent(
          uri,
          () => BookChapter(
            name,
            uri,
            body: body,
            updatedLabel: source.isLegadoTextFeed
                ? bookLabel(
                    published.isNotEmpty ? published : field(entry, 'updated'),
                  )
                : '',
          ),
        );
      }
    }
    return (book, items.values.toList());
  }
}

BookChapter? _comicFeedChapter(
  BookSource source,
  Uri base,
  XmlElement entry,
  String title,
) {
  final enclosures = <String>[];
  final articles = <String>[];
  for (final element in entry.childElements) {
    final name = element.name.local;
    if (name != 'enclosure' && name != 'link') continue;
    final link =
        element.getAttribute('url') ??
        element.getAttribute('href') ??
        element.innerText;
    if (name == 'enclosure' || element.getAttribute('rel') == 'enclosure') {
      final target = Uri.tryParse(link.trim());
      if (element.getAttribute('type')?.startsWith('image/') == true ||
          (target != null && isBookImageAddress(target))) {
        enclosures.add(link);
      }
    } else if (element.getAttribute('rel') case null || 'alternate') {
      articles.add(link);
    }
  }
  final links = [...enclosures, ...articles];
  for (final link in links) {
    if (link.trim().isEmpty) continue;
    try {
      final target = base.resolve(link.trim());
      final uri = source.resolve(base, link, media: isBookImageAddress(target));
      return BookChapter(title, uri);
    } on FormatException {
      continue;
    }
  }
  return null;
}

String _encodeQuery(BookSource source, String query) => encodeDocumentComponent(
  query,
  source.searchCharset == 'utf-8' ? utf8 : gbk,
);

void _requireNovelSource(BookSource source) {
  if (source.kind == BookKind.text &&
      source.endpoint.host.replaceFirst(RegExp(r'^www\.'), '') == 'dict.cn') {
    throw const FormatException('海词渠道提供词典释义，缺少小说详情、目录和章节正文');
  }
}

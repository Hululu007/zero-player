import 'dart:io';

import '../../../core/network/network_target_policy.dart';
import '../../sources/domain/video_source.dart';
import 'biquge7_legacy_source_fix.dart';
import 'book_catalog_rules.dart';
import 'fanfanu_legacy_source_fix.dart';
import 'jhsssd_legacy_source_fix.dart';
import 'jingzhi_legacy_source_fix.dart';
import 'legado_source.dart';
import 'legado_reading_queries.dart';
import 'legado_web_options.dart';
import 'legado_source_fixes.dart';
import 'kuwo_legacy_source_fix.dart';
import 'qq_reading_legacy_source_fix.dart';
import 'sfwx_legacy_source_fix.dart';
import 'shubang_legacy_source_fix.dart';
import 'yuque_legacy_source_fix.dart';
import 'yingyu_legacy_source_fix.dart';
import 'zhongyi_legacy_source_fix.dart';

enum BookKind { text, audio, comic }

enum BookFormat { html, feed, featured, shuyin, bookan, ximalaya, lit2go }

final _bookImagePath = RegExp(
  r'\.(?:png|jpe?g|webp|gif)$',
  caseSensitive: false,
);

bool isBookImageAddress(Uri uri) => _bookImagePath.hasMatch(uri.path);

String bookLabel(Object? value, [int limit = 160]) {
  final text = value is String
      ? value
            .replaceAll(
              RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]'),
              ' ',
            )
            .trim()
      : '';
  return text.length <= limit ? text : text.substring(0, limit);
}

Uri publicBookUri(Uri uri, {bool legacyQueryEncoding = false}) {
  NetworkTargetPolicy.validateUri(
    uri,
    legacyQueryEncoding: legacyQueryEncoding,
  );
  final host = uri.host.toLowerCase();
  if (uri.scheme != 'https' ||
      uri.port != 443 ||
      uri.authority.contains('@') ||
      uri.toString().length > 2048 ||
      !RegExp(
        r'^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]*$',
      ).hasMatch(host) ||
      InternetAddress.tryParse(host) != null ||
      host.endsWith('.localhost') ||
      host.endsWith('.local') ||
      host.endsWith('.internal') ||
      host.endsWith('.home.arpa')) {
    throw const FormatException('来源仅允许公网 HTTPS 域名');
  }
  return uri.removeFragment();
}

/// Old Legado exports often advertise HTTP even where the publisher offers TLS.
Uri legacyBookUri(Uri uri, {bool legacyQueryEncoding = false}) => publicBookUri(
  uri.scheme == 'http' && uri.port == 80
      ? uri.replace(scheme: 'https', port: 443)
      : uri,
  legacyQueryEncoding: legacyQueryEncoding,
);

// External navigation must be a literal HTTPS page on the source itself.
// Keep search parameters, never a form, script, redirect or login credential.
Uri? legadoUserPage(Uri endpoint, Uri base, Object? address) {
  if (address is! String) return null;
  final raw = address.trim();
  if (raw.isEmpty ||
      raw.length > 2048 ||
      raw.startsWith('//') ||
      !RegExp(
        r'^(?:https?://|/|\./|[a-z0-9_-]+[./])',
        caseSensitive: false,
      ).hasMatch(raw) ||
      RegExp(r'[\x00-\x20\\{}<>"#@,]').hasMatch(raw)) {
    return null;
  }
  try {
    final target = legacyBookUri(base.resolve(raw));
    if (target.origin != endpoint.origin ||
        RegExp(
          r'[\\{}<>"@,;\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]',
        ).hasMatch(Uri.decodeComponent(target.toString()))) {
      return null;
    }
    for (final pair in target.queryParametersAll.entries) {
      if (!const {
            'q',
            'keyword',
            'key',
            'searchkey',
            'word',
            'wd',
            'page',
            'id',
            'bookid',
            'chapterid',
            'type',
            'lang',
            'action',
            'mod',
          }.contains(pair.key.toLowerCase()) ||
          pair.value.length != 1 ||
          !RegExp(
            r'^[\p{L}\p{N} _.~-]{0,128}$',
            unicode: true,
          ).hasMatch(pair.value.single)) {
        return null;
      }
    }
    return target;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

// The ordinary rolling shelf window and the complete transfer catalogue have
// different jobs. Never truncate a download plan to the shelf window.
const bookChapterCatalogLimit = 24000;
const bookTransferCatalogLimit = 100000;
const bookChapterCatalogPageBytes = 8 * 1024 * 1024;
const bookChapterPageLimit = 1200;

final class BookSource {
  BookSource.fromJson(Map data, {this.builtin = false})
    : name = bookLabel(data['name']),
      group = bookLabel(data['group'], 60),
      kind = BookKind.values.byName(data['kind'] as String),
      format = BookFormat.values.byName(data['format'] as String),
      endpoint = publicBookUri(Uri.parse(data['url'] as String)),
      search = _rule(data['search'], 1024),
      searchForm = _form(data['searchForm']),
      searchCharset = data['searchCharset'] as String? ?? 'utf-8',
      discover = _rule(data['discover'], 1024),
      discoveryCategories = LegadoSource.readCategories(
        data['discoveryCategories'],
      ),
      sample = bookLabel(data['sample'], 80),
      rules = _rules(data['rules']),
      jsonCatalog = _jsonCatalog(data['jsonCatalog']),
      legado = data['legado'] == null
          ? null
          : LegadoSource.fromJson(_repairedLegadoRules(data)),
      mediaHosts = _hosts(_comicMediaHosts(data)),
      originNote = bookLabel(data['originNote'], 240),
      sourceKey = _rule(data['sourceKey'], 2048),
      updatedAt = data['updatedAt'] as int? ?? 0,
      adultEvidence = data['adultEvidence'] == true,
      defaultEnabled = data['defaultEnabled'] != false,
      directAudio = data['directAudio'] == true {
    if (legado?.webFile == true &&
        (!hasLegadoDownloads || legado!.separateReading)) {
      throw const FormatException('电子书文件源的类型或下载规则无效');
    }
    if (legado?.separateReading == true) {
      final spec = legado!;
      final chapter = spec.chapterSite;
      if (endpoint != spec.fixedReadingSite ||
          (chapter != null &&
              publicBookUri(chapter.origin).host ==
                  declaredLegadoSearch?.host) ||
          declaredLegadoSearch == null ||
          spec.originalHost == endpoint.host ||
          spec.originalHost.isEmpty ||
          publicBookUri(Uri.https(spec.originalHost, '/')).host !=
              spec.originalHost) {
        throw const FormatException('书源声明的搜索站或阅读站不一致');
      }
    }
    final rawFeatured = data['featured'];
    if (rawFeatured != null &&
        (rawFeatured is! List || rawFeatured.length > 80)) {
      throw const FormatException('精选作品数量无效');
    }
    featured = List.unmodifiable([
      for (final row in rawFeatured as List? ?? const [])
        Book(
          id,
          kind,
          bookLabel(row['title']),
          bookLabel(row['author']),
          resolve(endpoint, row['url'] as String),
          description: bookLabel(row['description'], 600),
          latestChapter: bookLabel(row['latestChapter']),
          updatedLabel: bookLabel(row['updatedLabel']),
        ),
    ]);
    if (name.isEmpty ||
        (format == BookFormat.shuyin &&
            (kind != BookKind.audio ||
                endpoint.toString() !=
                    'https://m.mekui.com/ecmsapi/index.php')) ||
        (format == BookFormat.bookan &&
            (kind != BookKind.audio ||
                endpoint.toString() !=
                    'https://api.bookan.com.cn/voice/book/list')) ||
        (format == BookFormat.ximalaya &&
            (kind != BookKind.audio ||
                endpoint.toString() !=
                    'https://mobile.ximalaya.com/mobile/v1/album/track')) ||
        (format == BookFormat.lit2go &&
            (kind != BookKind.audio ||
                endpoint.toString() != 'https://etc.usf.edu/lit2go/books/')) ||
        !const {'utf-8', 'gbk', 'gb2312', 'gb18030'}.contains(searchCharset) ||
        (directAudio && kind != BookKind.audio) ||
        (format == BookFormat.featured && featured.isEmpty) ||
        (legado == null &&
            format == BookFormat.html &&
            (!(rules['catalogSearch'] == 'true' && hasDiscovery) &&
                    (search.isEmpty ||
                        (!search.contains('{key}') &&
                            !searchForm.values.any(
                              (value) => value.contains('{key}'),
                            ))) ||
                (!jsonCatalog.containsKey('search') &&
                    [
                      'list',
                      'title',
                      'book',
                    ].any((key) => !rules.containsKey(key))))) ||
        (legado == null &&
            format != BookFormat.feed &&
            format != BookFormat.shuyin &&
            format != BookFormat.bookan &&
            format != BookFormat.ximalaya &&
            format != BookFormat.lit2go &&
            [
              'chapters',
              'chapterTitle',
              'chapterUrl',
              if (!directAudio) 'content',
            ].any((key) => !rules.containsKey(key)))) {
      throw const FormatException('来源缺少名称或必要的搜索、目录及正文规则');
    }
    if (format == BookFormat.html &&
        jsonCatalog.values.any((stage) => !stage.fields.containsKey('url'))) {
      throw const FormatException('静态 JSON 规则必须声明作品地址字段');
    }
    if (search.isNotEmpty) {
      resolve(endpoint, search.replaceAll('{key}', 'test'));
    }
    if (discover.isNotEmpty) resolve(endpoint, discover);
  }

  final String name, group, search, discover, sample, originNote, sourceKey;
  final String searchCharset;
  final int updatedAt;
  final Map<String, BookCatalogRules> jsonCatalog;
  final Map<String, String> searchForm;
  final BookKind kind;
  final BookFormat format;
  final Uri endpoint;
  final bool builtin;
  final bool defaultEnabled;
  final bool adultEvidence;
  final bool directAudio;
  final LegadoSource? legado;
  final List<LegadoCategory> discoveryCategories;
  late final List<Book> featured;
  final Map<String, String> rules;
  final Set<String> mediaHosts;

  late final String id = sourceKey.isEmpty
      ? legacyId
      : stableId('legado:${kind.name}:${format.name}:$sourceKey');

  late final String legacyId = _legacyId();

  String _legacyId() {
    // Subscription updates and blacklist entries identify the declared
    // source even if its rules name a different site for reading.
    final identity = legado?.separateReading == true
        ? legado!.originalHost
        : endpoint.host;
    final host = identity.replaceFirst(RegExp(r'^www\.'), '');
    return stableId(
      '${kind.name}:${format.name}:$host'
      '${format == BookFormat.feed ? endpoint.path + endpoint.query : ''}',
    );
  }

  bool get isLegadoTextFeed =>
      kind == BookKind.text && format == BookFormat.feed && legado != null;

  bool get hasDiscovery =>
      format != BookFormat.html ||
      discover.isNotEmpty ||
      discoveryCategories.isNotEmpty ||
      (legado != null &&
          legado!.enabledExplore &&
          legado!.categories.isNotEmpty);

  bool get hasSearch =>
      format != BookFormat.html ||
      search.isNotEmpty ||
      (rules['catalogSearch'] == 'true' && hasDiscovery) ||
      (legado?.search.isNotEmpty ?? false);

  late final Uri? declaredLegadoSearch =
      kind == BookKind.text && format == BookFormat.html
      ? legado?.declaredSearch(endpoint)
      : null;

  late final Uri? alternateLegadoSearch = _searchEndpoint();

  Uri? _searchEndpoint() {
    if (kind != BookKind.text || format != BookFormat.html) return null;
    final target = declaredLegadoSearch ?? legado?.alternateSearch(endpoint);
    return target == null ? null : publicBookUri(target);
  }

  // The source key and each approved role remain part of risk checks even
  // when the main reading endpoint differs from the imported identifier.
  Iterable<String> get additionalLegadoHosts sync* {
    final spec = legado;
    if (spec == null) return;
    if (spec.originalHost.isNotEmpty) yield spec.originalHost;
    if (spec.separateReading) {
      yield declaredLegadoSearch!.host;
      if (spec.chapterSite case final site?) yield site.origin.host;
    }
  }

  bool get needsSearchReview =>
      kind == BookKind.text &&
      format == BookFormat.html &&
      (legado?.scriptedSearchPost == true || alternateLegadoSearch != null);

  bool get hasLegadoSupplement =>
      kind == BookKind.text &&
      format == BookFormat.html &&
      legado?.webFile != true &&
      (legado?.rules['subContent'] ?? '').isNotEmpty;

  bool get hasLegadoBatch =>
      kind == BookKind.text &&
      format == BookFormat.html &&
      legado?.webFile != true &&
      legado?.chapterSite == null &&
      // cacheContent returns only the body, without the source document.
      !hasLegadoSupplement &&
      (legado?.rules['contentBatch'] ?? '').isNotEmpty;

  late final readingQueries = supportsLegadoCookies
      ? LegadoReadingQueries.fromRules(endpoint, legado!)
      : LegadoReadingQueries.none;

  bool get supportsLegadoCookies =>
      kind == BookKind.text &&
      format == BookFormat.html &&
      endpoint.scheme == 'https' &&
      legado != null &&
      !legado!.webFile;

  bool get supportsLegadoLookup =>
      supportsLegadoCookies &&
      legado!.search.isNotEmpty &&
      !legado!.separateReading &&
      alternateLegadoSearch == null;

  bool get supportsLegadoSearchRedirect =>
      kind == BookKind.text &&
      format == BookFormat.html &&
      endpoint.scheme == 'https' &&
      legado?.declaresSearchForm == true &&
      !legado!.separateReading &&
      alternateLegadoSearch == null;

  bool get hasLegadoWeb =>
      kind == BookKind.text && legado?.requestsRendering == true;

  bool get hasLegadoDownloads =>
      kind == BookKind.text &&
      format == BookFormat.html &&
      (legado?.fileIndex == true ||
          (legado?.rules['downloadUrls'] ?? '').isNotEmpty);

  Uri? get legadoLoginPage => kind == BookKind.text ? legado?.loginPage : null;

  bool get hasLegadoHelpers =>
      kind == BookKind.text &&
      (legado?.usesUrlScripts == true ||
          legado?.headerScript.isNotEmpty == true ||
          hasLegadoSupplement ||
          hasLegadoDownloads ||
          legado?.separateReading == true ||
          legado?.adjustsRate == true ||
          legado?.usesFonts == true ||
          legado?.usesZip == true ||
          legado?.usesRuleCipher == true ||
          legado?.readsResponses == true ||
          legado?.asksBrowser == true ||
          legado?.walksCatalog == true ||
          legado?.listRequests.isNotEmpty == true ||
          legado?.usesBookState == true ||
          legado?.usesCache == true ||
          legado?.usesExploreChoices == true ||
          legado?.sharesVariable == true ||
          legado?.readsNavigation == true ||
          legado?.sharesExplore == true ||
          legado?.sharesSearch == true);

  bool get needsScriptReview =>
      needsSearchReview || hasLegadoBatch || hasLegadoWeb || hasLegadoHelpers;

  bool get hasSearchPages =>
      kind == BookKind.text &&
      format == BookFormat.html &&
      (legado == null
          ? [search, ...searchForm.values].any((s) => s.contains('{page}'))
          : LegadoCategory('', legado!.search).paginated);

  bool acceptsBookAddress(Uri uri) =>
      (legado?.bookUrlPattern.isNotEmpty ?? false) && uri.host == endpoint.host;

  Uri resolve(Uri base, String raw, {bool media = false}) {
    final target = base.resolve(raw.trim());
    return requestTarget(
      legado == null
          ? target
          : legacyBookUri(target, legacyQueryEncoding: true),
      media: media,
    );
  }

  Uri requestTarget(Uri target, {bool media = false}) {
    final uri = publicBookUri(
      target,
      legacyQueryEncoding: legado != null || searchCharset != 'utf-8',
    );
    if (uri.host != endpoint.host &&
        !(media && mediaHosts.contains(uri.host))) {
      throw const FormatException('来源地址超出已审查的域名范围');
    }
    return uri;
  }

  Map<String, Object?> toJson() => {
    'name': name,
    'group': group,
    'kind': kind.name,
    'format': format.name,
    'url': endpoint.toString(),
    'search': search,
    if (searchForm.isNotEmpty) 'searchForm': searchForm,
    if (searchCharset != 'utf-8') 'searchCharset': searchCharset,
    'discover': discover,
    if (discoveryCategories.isNotEmpty)
      'discoveryCategories': discoveryCategories
          .map((item) => item.toJson())
          .toList(),
    'sample': sample,
    'rules': rules,
    if (jsonCatalog.isNotEmpty)
      'jsonCatalog': jsonCatalog.map(
        (stage, rules) => MapEntry(stage, rules.fields),
      ),
    if (legado != null) 'legado': legado!.toJson(),
    'mediaHosts': mediaHosts.toList(),
    'originNote': originNote,
    if (sourceKey.isNotEmpty) 'sourceKey': sourceKey,
    if (updatedAt != 0) 'updatedAt': updatedAt,
    if (adultEvidence) 'adultEvidence': true,
    if (directAudio) 'directAudio': true,
    if (!defaultEnabled) 'defaultEnabled': false,
    if (featured.isNotEmpty)
      'featured': featured.map((b) => b.toJson()).toList(),
  };

  static String _rule(Object? input, int limit) {
    if (input == null || input == '') return '';
    if (input is! String ||
        input.length > limit ||
        RegExp(
          r'[<\\\x00-\x1f\x7f]|@js\b|javascript:|\{\{|\}\}',
          caseSensitive: false,
        ).hasMatch(input)) {
      throw const FormatException('仅支持有界的静态来源规则');
    }
    return input.trim();
  }

  static Map<String, BookCatalogRules> _jsonCatalog(Object? input) {
    if (input == null) return const {};
    if (input is! Map ||
        input.entries.any(
          (entry) =>
              (entry.key != 'search' && entry.key != 'discover') ||
              entry.value is! Map,
        )) {
      throw const FormatException('JSON 书目规则阶段无效');
    }
    return Map.unmodifiable({
      for (final entry in input.entries)
        entry.key as String: BookCatalogRules.fromJson(entry.value as Map),
    });
  }

  static Map<String, String> _rules(Object? raw) {
    if (raw == null) return const {};
    if (raw is! Map || raw.length > 40) throw const FormatException('规则数量无效');
    return Map.unmodifiable(
      {
        for (final entry in raw.entries)
          if (const {
            'list',
            'title',
            'author',
            'book',
            'description',
            'cover',
            'category',
            'wordCount',
            'latest',
            'rank',
            'updated',
            'discoverCover',
            'discoverRank',
            'discoverWordCount',
            'discoverLatest',
            'discoverUpdated',
            'nextDiscover',
            'infoDescription',
            'infoWordCount',
            'infoUpdated',
            'infoLatest',
            'infoCategory',
            'discoverCategory',
            'discoverList',
            'discoverTitle',
            'discoverAuthor',
            'discoverBook',
            'discoverDescription',
            'catalogSearch',
            'discoverAuthorHeading',
            'toc',
            'chapters',
            'chapterTitle',
            'chapterUrl',
            'nextToc',
            'tocPageLinks',
            'content',
            'nextContent',
          }.contains(entry.key))
            entry.key as String: _rule(entry.value, 240),
      }..removeWhere((key, value) => value.isEmpty),
    );
  }

  static Map<String, String> _form(Object? raw) {
    if (raw == null) return const {};
    if (raw is! Map || raw.length > 16) {
      throw const FormatException('搜索表单字段数量无效');
    }
    return Map.unmodifiable(
      raw.map((key, value) {
        if (key is! String || !RegExp(r'^[\w.-]{1,64}$').hasMatch(key)) {
          throw const FormatException('搜索表单字段名无效');
        }
        return MapEntry(key, _rule(value, 512));
      }),
    );
  }

  static Set<String> _hosts(Object? raw) {
    if (raw == null) return const {};
    if (raw is! List || raw.length > 6) throw const FormatException('音频域名数量无效');
    return Set.unmodifiable(
      raw.map((host) {
        if (host is! String) throw const FormatException('音频域名无效');
        final uri = publicBookUri(Uri(scheme: 'https', host: host));
        return uri.host;
      }),
    );
  }
}

bool _xinmanhuaImageRule(Map data) {
  final legado = data['legado'];
  final rules = legado is Map ? legado['rules'] : null;
  final content = rules is Map ? rules['content'] : null;
  final endpoint = Uri.tryParse('${data['url']}');
  return endpoint?.scheme == 'https' &&
      endpoint?.host == 'xapi.xinmanhua.net' &&
      (endpoint?.path.isEmpty == true || endpoint?.path == '/') &&
      rules is Map &&
      rules['chapterUrl'] ==
          r'https://xapi.xinmanhua.net/chapters/{$.id}/qualitywebs' &&
      content is String &&
      content.startsWith(
        r'$.data[*].attributes.url'
        '\n@js:',
      );
}

bool _manmanComicRule(Map data) {
  final endpoint = Uri.tryParse('${data['url']}');
  final legado = data['legado'];
  final rules = legado is Map ? legado['rules'] : null;
  return endpoint?.scheme == 'https' &&
      endpoint?.host == 'www.manmanapp.com' &&
      (endpoint?.path.isEmpty == true || endpoint?.path == '/') &&
      rules is Map &&
      rules['chapterUrl'] ==
          r'https://www.manmanapp.com/comic/detail-{{$.id}}.html' &&
      const {'class.man_img@html', '.man_img@html'}.contains(rules['content']);
}

Map _repairedLegadoRules(Map data) {
  var legado = _comicLegadoRules(data);
  if (legado.containsKey('loginPage')) {
    final endpoint = Uri.parse(data['url'] as String);
    final page = legadoUserPage(endpoint, endpoint, legado['loginPage']);
    legado = Map.of(legado)..remove('loginPage');
    if (page != null) legado['loginPage'] = page.toString();
  }
  legado = repairDushuLegadoSource(data, legado);
  legado = repairKuwoLegadoSource(data, legado);
  legado = repairYuqueLegadoSource(data, legado);
  legado = repairJingzhiLegadoSource(data, legado);
  legado = repairZhongyiLegadoSource(data, legado);
  legado = repairShubangLegadoSource(data, legado);
  legado = repairYingyuLegadoSource(data, legado);
  legado = repairQqReadingLegadoSource(data, legado);
  legado = repairFanfanuLegadoSource(data, legado);
  legado = repairSfwxLegadoSource(data, legado);
  legado = repairBiquge7LegadoSource(data, legado);
  return repairJhsssdLegadoSource(data, legado);
}

Map _comicLegadoRules(Map data) {
  final legado = data['legado'] as Map;
  if (_xinmanhuaImageRule(data)) {
    return {
      ...legado,
      'rules': {
        ...legado['rules'] as Map,
        'content': r'$.data[*].attributes.url',
      },
    };
  }
  if (_manmanComicRule(data)) {
    return {
      ...legado,
      if ('${legado['search']}'.contains('/search/word-{{key}}.html'))
        'search': 'https://www.manmanapp.com/search/index.html?keyword={{key}}',
    };
  }
  return legado;
}

Object? _comicMediaHosts(Map data) {
  final host = _xinmanhuaImageRule(data)
      ? 'works.xinmanhua.net'
      : _manmanComicRule(data)
      ? 'images.tmanga.com'
      : null;
  return host == null
      ? data['mediaHosts']
      : [...?data['mediaHosts'] as List?, host];
}

typedef BookDiscoveryPage = ({List<Book> books, String? next});

final class Book {
  Book(
    this.sourceId,
    this.kind,
    this.title,
    this.author,
    this.uri, {
    this.description = '',
    this.cover = '',
    this.category = '',
    this.legadoKinds = const [],
    this.request = '',
    this.wordCount = '',
    this.latestChapter = '',
    this.updatedLabel = '',
    this.rankLabel = '',
    this.alternateLabels = '',
    this.documentFormat = '',
    this.variables = const {},
  });
  final Map<String, String> variables;
  // Preserve the boundaries of multi-value kind rules without changing the
  // displayed label or splitting an individual label at spaces.
  final List<String> legadoKinds;
  String get legadoKind =>
      legadoKinds.length > 1 ? legadoKinds.join(',') : category;

  static List<String> _readKinds(Map data) {
    final labels = data['legadoKinds'];
    if (labels is! List ||
        labels.length < 2 ||
        labels.length > 80 ||
        labels.any(
          (label) =>
              label is! String ||
              label.isEmpty ||
              label.length > 160 ||
              bookLabel(label) != label,
        ) ||
        labels.join(' ') != bookLabel(data['category'])) {
      return const [];
    }
    return List<String>.unmodifiable(labels);
  }

  final String sourceId, title, author, description, request, cover, category;
  final String wordCount, latestChapter, updatedLabel, rankLabel;
  final String documentFormat, alternateLabels;
  final BookKind kind;
  final Uri uri;
  late final String id = stableId(
    '$sourceId:${legadoResourceIdentity(uri, request)}',
  );

  Map<String, Object?> toJson() => {
    'source': sourceId,
    'kind': kind.name,
    'title': title,
    'author': author,
    'url': uri.toString(),
    'description': description,
    'cover': cover,
    'category': category,
    if (legadoKinds.length > 1) 'legadoKinds': legadoKinds,
    if (wordCount.isNotEmpty) 'wordCount': wordCount,
    if (latestChapter.isNotEmpty) 'latestChapter': latestChapter,
    if (updatedLabel.isNotEmpty) 'updatedLabel': updatedLabel,
    if (alternateLabels.isNotEmpty) 'alternateLabels': alternateLabels,
    if (rankLabel.isNotEmpty) 'rankLabel': rankLabel,
    if (documentFormat.isNotEmpty) 'documentFormat': documentFormat,
    if (variables.isNotEmpty) 'variables': variables,
    if (request.isNotEmpty) 'request': request,
  };
  factory Book.fromJson(Map data) => Book(
    data['source'] as String,
    BookKind.values.byName(data['kind'] as String),
    bookLabel(data['title']),
    bookLabel(data['author']),
    Uri.parse(data['url'] as String),
    description: bookLabel(data['description'], 4000),
    cover: data['cover'] as String? ?? '',
    category: bookLabel(data['category']),
    legadoKinds: _readKinds(data),
    variables: legadoVariables(data['variables']),
    request: data['request'] as String? ?? '',
    wordCount: bookLabel(data['wordCount']),
    latestChapter: bookLabel(data['latestChapter']),
    updatedLabel: bookLabel(data['updatedLabel']),
    rankLabel: bookLabel(data['rankLabel']),
    alternateLabels: bookLabel(data['alternateLabels'], 680),
    documentFormat:
        const {'txt', 'epub', 'pdf'}.contains(data['documentFormat'])
        ? data['documentFormat'] as String
        : '',
  );

  Book withDetails(Book details, {bool? canRename}) {
    final name =
        (canRename == true || title.isEmpty) && details.title.isNotEmpty
        ? details.title
        : title;
    final writer =
        (canRename != false || author.isEmpty) && details.author.isNotEmpty
        ? details.author
        : author;
    // Keep the other spelling for content policy even after a library reload.
    final labels = canRename == null
        ? alternateLabels
        : {
            if (name != title) title,
            if (name != details.title) details.title,
            if (writer != author) author,
            if (writer != details.author) details.author,
            ...alternateLabels.split(' · '),
            ...details.alternateLabels.split(' · '),
          }.where((label) => label.isNotEmpty).join(' · ');
    return Book(
      sourceId,
      kind,
      name,
      writer,
      uri,
      alternateLabels: bookLabel(labels, 680),
      request: request,
      variables: details.variables.isEmpty ? variables : details.variables,
      description: details.description.isEmpty
          ? description
          : details.description,
      cover: details.cover.isEmpty ? cover : details.cover,
      category: details.category.isEmpty ? category : details.category,
      legadoKinds: details.category.isEmpty ? legadoKinds : details.legadoKinds,
      rankLabel: rankLabel,
      documentFormat: documentFormat,
      wordCount: details.wordCount.isEmpty ? wordCount : details.wordCount,
      latestChapter: details.latestChapter.isEmpty
          ? latestChapter
          : details.latestChapter,
      updatedLabel: details.updatedLabel.isEmpty
          ? updatedLabel
          : details.updatedLabel,
    );
  }
}

final class BookChapter {
  BookChapter(
    this.title,
    this.uri, {
    this.body = '',
    this.request = '',
    this.volume = '',
    this.nextChapterId,
    this.catalogTitle = '',
    Map<String, String> variables = const {},
    this.catalogVariables = const {},
    this.isVip = false,
    this.isPaid = false,
    this.updatedLabel = '',
    this.index,
  }) : chapterVariables = variables {
    if (catalogVariables.isNotEmpty &&
        (variableSize > 8192 ||
            catalogVariables.length + chapterVariables.length > 64)) {
      throw const FormatException('书源变量过长');
    }
  }

  static int _variableSize(Map<String, String> scope) => scope.entries.fold(
    0,
    (size, pair) => size + pair.key.length + pair.value.length,
  );

  int get chapterVariableSize => _variableSize(chapterVariables);
  int get catalogVariableSize => _variableSize(catalogVariables);
  int get variableSize => chapterVariableSize + catalogVariableSize;

  final Map<String, String> chapterVariables;
  // Existing callers read the values visible on this chapter, including
  // the resolved catalog address and pre-update values.
  late final Map<String, String> variables = catalogVariables.isEmpty
      ? chapterVariables
      : Map.unmodifiable({
          ...catalogVariables,
          for (final entry in chapterVariables.entries)
            if (entry.value.isNotEmpty ||
                !catalogVariables.containsKey(entry.key))
              entry.key: entry.value,
        });
  // Book-level values introduced by the Legado catalog. Keep only the
  // difference from the book, separate from chapter-specific overrides.
  final Map<String, String> catalogVariables;
  final bool isVip, isPaid;
  final String updatedLabel;
  final int? index;
  // The original label remains the input to chapter rules on retries.
  final String catalogTitle;
  String get ruleTitle => catalogTitle.isEmpty ? title : catalogTitle;
  bool titlesAllowed(bool Function(String) allowed) =>
      allowed(title) && (catalogTitle.isEmpty || allowed(catalogTitle));

  BookChapter withContentTitle(String value) {
    final clean = bookLabel(value);
    if (clean.isEmpty || clean == title) return this;
    return forDownload(
      formattedTitle: clean,
      originalTitle: clean == ruleTitle ? '' : ruleTitle,
      keepBody: true,
    );
  }

  BookChapter forDownload({
    int? position,
    String? next,
    String? formattedTitle,
    String? formattedVolume,
    String? originalTitle,
    bool keepBody = false,
  }) => BookChapter(
    formattedTitle ?? title,
    uri,
    body: keepBody ? body : '',
    catalogTitle: originalTitle ?? catalogTitle,
    request: request,
    volume: formattedVolume ?? volume,
    variables: chapterVariables,
    catalogVariables: catalogVariables,
    isVip: isVip,
    isPaid: isPaid,
    updatedLabel: updatedLabel,
    index: position ?? index,
    nextChapterId: next ?? nextChapterId,
  );

  // Keep only the identity, never a second address supplied by a rule.
  final String? nextChapterId;
  final String title;
  final Uri uri;
  final String body, request, volume;
  late final String id = stableId(legadoResourceIdentity(uri, request));

  Map<String, Object?> toJson() => {
    'title': title,
    'url': uri.toString(),
    if (chapterVariables.isNotEmpty) 'variables': chapterVariables,
    if (request.isNotEmpty) 'request': request,
    if (catalogVariables.isNotEmpty) 'catalogVariables': catalogVariables,
    if (volume.isNotEmpty) 'volume': volume,
    if (catalogTitle.isNotEmpty) 'catalogTitle': catalogTitle,
    'index': ?index,
    if (isVip) 'vip': true,
    if (isPaid) 'paid': true,
    if (updatedLabel.isNotEmpty) 'updated': updatedLabel,
    'nextChapterId': ?nextChapterId,
  };
  // A standalone chapter always carries its full context. Shelf rows can
  // refer to the first row with the same snapshot in this exact list.
  // Rebuild references on every write so edits and reordering stay local.
  static List<Map<String, Object?>> encodeCatalog(List<BookChapter> chapters) {
    final indices = Map<Map<String, String>, int>.identity();
    final rows = <Map<String, Object?>>[];
    for (final chapter in chapters) {
      final row = chapter.toJson();
      final scope = chapter.catalogVariables;
      if (scope.isNotEmpty) {
        final first = indices.putIfAbsent(scope, () => rows.length);
        if (first != rows.length) row['catalogVariables'] = first;
      }
      rows.add(row);
    }
    return rows;
  }

  static List<BookChapter> decodeCatalog(List rows) {
    final scopes = <int, Map<String, String>>{};
    final chapters = <BookChapter>[];
    for (final (index, row) in rows.indexed) {
      if (row is! Map) continue;
      final saved = row['catalogVariables'];
      if (saved is int) {
        // Only an earlier, fully validated map can be used. No recursion
        // or reference to another catalog is possible.
        final scope = scopes[saved];
        if (scope == null) throw const FormatException('目录变量引用无效');
        chapters.add(BookChapter._fromRow(row, scope));
      } else {
        final chapter = BookChapter.fromJson(row);
        if (saved is Map) scopes[index] = chapter.catalogVariables;
        chapters.add(chapter);
      }
    }
    return chapters;
  }

  factory BookChapter.fromJson(Map data) =>
      BookChapter._fromRow(data, legadoVariables(data['catalogVariables']));

  factory BookChapter._fromRow(Map data, Map<String, String> scope) =>
      BookChapter(
        bookLabel(data['title']),
        Uri.parse(data['url'] as String),
        variables: legadoVariables(data['variables']),
        request: data['request'] as String? ?? '',
        catalogVariables: scope,
        volume: bookLabel(data['volume']),
        catalogTitle: bookLabel(data['catalogTitle']),
        index: data['index'] as int?,
        isVip: data['vip'] == true,
        isPaid: data['paid'] == true,
        updatedLabel: bookLabel(data['updated']),
        nextChapterId: data['nextChapterId'] as String?,
      );
}

List<BookChapter> withChapterBoundaries(
  List<BookChapter> chapters, {
  bool stopAtFirst = false,
  bool onlyMissing = false,
}) {
  // A Legado next-page button on the final chapter can return to chapter
  // one. This identifies a pagination boundary, not a reader navigation action.
  if (chapters.length < 2) return chapters;
  final count = stopAtFirst ? chapters.length : chapters.length - 1;
  for (var i = 0; i < count; i++) {
    final item = chapters[i];
    if (onlyMissing && item.nextChapterId != null) continue;
    final next = i + 1 < chapters.length ? chapters[i + 1] : chapters.first;
    chapters[i] = item.forDownload(next: next.id, keepBody: true);
  }
  return chapters;
}

String bookIdentity(String value) => value.toLowerCase().replaceAll(
  RegExp(r'[\s\p{P}\p{S}]+', unicode: true),
  '',
);

/// Invalid optional metadata must not discard an otherwise readable book.
String bookCoverAddress(Uri base, String address) {
  if (address.trim().isEmpty || address.length > 4096) return '';
  try {
    var uri = base.resolve(address.trim());
    if (uri.scheme == 'http') uri = uri.replace(scheme: 'https');
    if (uri.scheme != 'https' || uri.userInfo.isNotEmpty || uri.host.isEmpty) {
      return '';
    }
    return uri.toString();
  } on FormatException {
    return '';
  }
}

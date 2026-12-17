import 'dart:convert';

import '../../domain/book.dart';
import '../../domain/book_source_risk.dart';
import '../../domain/legado_source.dart';
import 'legado_css.dart';
import 'legado_discovery.dart';
import 'legado_request.dart';

// Inline JS belongs to the source, not the URL options. Keep it inert
// until the user reviews the exact source revision.
Map<String, Object> _headerRule(Object? raw) {
  if (raw is! String) return const {};
  final rule = raw.trim();
  if (rule.length < 4) return const {};
  switch (rule.substring(0, 4).toLowerCase()) {
    case '@js:':
      return {'headerScript': rule.substring(4)};
    case '<js>':
      if (rule.length < 9 || !rule.toLowerCase().endsWith('</js>')) {
        return {'skippedHeader': true};
      }
      return {'headerScript': rule.substring(4, rule.length - 5)};
  }
  return const {};
}

BookSource importLegadoBook(Map raw, {bool stageSearchSites = false}) {
  final verifiedManman =
      '${raw['bookSourceType']}' == '2' &&
      _text(raw['bookSourceName']) == '🎨漫漫漫画' &&
      legadoAddressPart(_text(raw['bookSourceUrl'])) ==
          'https://www.manmanapp.com' &&
      _text(_map(raw['ruleContent'])['content']) == 'class.man_img@html';
  final type = '${raw['bookSourceType'] ?? 0}'.toLowerCase();
  final file = type == '3' || type == 'file';
  final kind = switch (type) {
    '0' || '' || 'text' || '3' || 'file' => 'text',
    '1' || 'audio' => 'audio',
    '2' || 'comic' || 'image' => 'comic',
    _ => throw const FormatException('仅支持文字书、有声书、漫画和电子书文件'),
  };
  final searchRule = verifiedManman
      ? 'https://www.manmanapp.com/search/index.html?keyword={{key}}'
      : raw.containsKey('searchUrl')
      ? _text(raw['searchUrl'])
      : _oldUrl(_text(raw['ruleSearchUrl']));
  final search = const {'#', 'about:blank'}.contains(searchRule.toLowerCase())
      ? ''
      : searchRule;
  final explore = legadoCategories(
    raw['exploreUrl'] ?? _oldUrl(_text(raw['ruleFindUrl']), discovery: true),
  );
  final bookUrlPattern = _text(raw['bookUrlPattern']);
  final direct = search.isEmpty && explore.isEmpty && bookUrlPattern.isEmpty;
  if (direct &&
      !file &&
      (kind != 'text' || _text(_map(raw['ruleContent'])['content']).isEmpty)) {
    throw const FormatException('缺少 Legado 搜索或发现入口');
  }
  final key = legadoAddressPart(_text(raw['bookSourceUrl']));
  final declared = _declaredEndpoint(_cleanSourceLabel(key, search));
  final declaredBase = declared == null
      ? Uri.parse('${_endpoint(_searchLiteral(search)).origin}/')
      : legacyBookUri(declared);
  // Keep a single allowed origin for desktop/mobile variants.
  final endpoint = kind == 'text'
      ? _searchSite(declaredBase, search)
      : declaredBase;
  final alternate = endpoint.host != declaredBase.host;
  final toc = _map(raw['ruleToc']);
  final rename = _map(raw['ruleBookInfo'])['canReName'];
  final chapterFields = <String, String>{
    if (rename == true || rename is num || _text(rename).isNotEmpty)
      'infoCanRename': '1',
    'contentTitle': _text(_map(raw['ruleContent'])['title']),
    'imageStyle': _text(_map(raw['ruleContent'])['imageStyle']).toUpperCase(),
    'chapterVip': _text(toc['isVip']),
    'chapterPaid': _text(toc['isPay']),
    'chapterUpdated': _text(toc['updateTime']),
    'preUpdateJs': _text(toc['preUpdateJs']),
    'formatJs': _text(toc['formatJs']),
  }..removeWhere((_, rule) => rule.isEmpty);
  final modern = _modernBookRules(raw, text: kind == 'text')
    ..removeWhere((_, rule) => rule.isEmpty);
  final rules = _oldBookRules(raw)
    ..removeWhere((_, rule) => rule.isEmpty)
    ..addAll(modern);
  // sourceRegex belongs to the chapter WebView only. In older exports the
  // same field sometimes contains a CSS selector on a plain HTTP source.
  final resource = _text(_map(raw['ruleContent'])['sourceRegex']);
  if (kind == 'text' &&
      resource.isNotEmpty &&
      [
        rules['chapterUrl'] ?? '',
        rules['nextContent'] ?? '',
        if ((rules['chapters'] ?? '').isEmpty) rules['searchLink'] ?? '',
        _text(raw['jsLib']),
      ].any(LegadoSource.declaresWebView)) {
    chapterFields['sourceRegex'] = resource;
  }
  final index = kind == 'text' && LegadoSource.hasFileIndex(rules);
  final webFile =
      file ||
      index ||
      (kind == 'text' &&
          rules['content'] == null &&
          rules['downloadUrls'] != null);
  if (file && !index && rules['downloadUrls'] == null) {
    throw const FormatException('电子书文件源缺少下载地址规则');
  }
  if (!webFile &&
      rules['content']?.isNotEmpty != true &&
      (kind != 'audio' || rules['chapters']?.isNotEmpty != true)) {
    throw const FormatException('缺少 Legado 正文或媒体规则');
  }
  final source = BookSource.fromJson({
    'name': raw['bookSourceName'],
    'url': '$endpoint',
    'kind': kind,
    'format': 'html',
    'group': raw['bookSourceGroup'],
    'sample': _map(raw['ruleSearch'])['checkKeyWord'],
    'mediaHosts': verifiedManman
        ? [
            if (raw['mediaHosts'] is List) ...raw['mediaHosts'] as List,
            'images.tmanga.com',
          ]
        : raw['mediaHosts'],
    'sourceKey': alternate
        ? 'alias:${endpoint.host}:${declaredBase.host}:${_sourceKey(key, declared, declaredBase)}'
        : _sourceKey(key, declared, endpoint),
    'updatedAt': int.tryParse('${raw['lastUpdateTime']}') ?? 0,
    'legado': {
      if (webFile) 'webFile': true,
      if (kind == 'text') 'concurrentRate': raw['concurrentRate'],
      'search': search,
      'explore': explore.map((category) => category.toJson()).toList(),
      'enabledExplore': raw['enabledExplore'] != false,
      if (kind == 'text' && raw['enabledCookieJar'] == true)
        'enabledCookieJar': true,
      if (alternate) 'originalHost': declaredBase.host,
      if (kind == 'text' &&
          (_text(raw['loginUrl']).isNotEmpty ||
              _text(raw['loginCheckJs']).isNotEmpty))
        'requiresLogin': true,
      if (kind == 'text' && raw['loginUrl'] is String)
        'loginPage': raw['loginUrl'],
      if (kind == 'text' && _text(_map(raw['ruleContent'])['webJs']).isNotEmpty)
        'usesBrowser': true,
      if (direct) 'directOnly': true,
      'bookUrlPattern': direct ? r'https?://[^/?#]+/[^#]+' : bookUrlPattern,
      'rules': rules,
      if (kind == 'text' && chapterFields.isNotEmpty)
        'chapterFields': chapterFields,
      'headers': legadoHeaders(raw['header'], endpoint),
      if (kind == 'text') ..._headerRule(raw['header']),
      'library': raw['jsLib'],
      'comment': _text(raw['bookSourceComment']),
    },
  });
  if (alternate) {
    final original = BookSource.fromJson({
      ...source.toJson(),
      'url': declaredBase.toString(),
      'sourceKey': _sourceKey(key, declared, declaredBase),
    });
    if (quarantinedBookSource(original) || adultBookSource(original)) {
      throw const FormatException('原书源受内容策略限制');
    }
  }
  final literal = _searchLiteral(search);
  if (literal.startsWith('https://') || literal.startsWith('http://')) {
    final target = legacyBookUri(
      endpoint.resolve(literal),
      legacyQueryEncoding: true,
    );
    final fixed = source.declaredLegadoSearch;
    if (fixed == null ||
        fixed.origin != target.origin ||
        fixed.path !=
            Uri.parse(legadoAddressPart(search).split('?').first).path) {
      source.requestTarget(target);
    } else {
      publicBookUri(fixed);
    }
  }
  if (stageSearchSites && kind == 'text' && !webFile) {
    return _stageReadingSite(source, declaredBase);
  }
  return source;
}

// Select a single reading origin at import. Retain the source identity,
// require the fixed search path to be reviewed and never expand mediaHosts.
BookSource _stageReadingSite(BookSource source, Uri declared) {
  final spec = source.legado!;
  final site = spec.fixedReadingSite;
  if (site == null ||
      site.host == source.endpoint.host ||
      site.host == declared.host) {
    return source;
  }
  final readingRules = {
    ...spec.toJson(),
    // Pin root-relative searches to their original site before changing
    // the reading origin. Uri.resolve would encode the template braces.
    if (spec.search.startsWith('/') && !spec.search.startsWith('//'))
      'search': '${source.endpoint.origin}${spec.search}',
    'originalHost': declared.host,
    'separateReading': true,
    'headers': legadoHeaders(spec.headers, site),
  };
  if (LegadoSource.fromJson(readingRules).declaredSearch(site) == null) {
    return source;
  }
  publicBookUri(site);
  if (quarantinedBookSource(source) || adultBookSource(source)) {
    throw const FormatException('原书源受内容策略限制');
  }
  final reading = BookSource.fromJson({
    ...source.toJson(),
    'url': site.toString(),
    'legado': readingRules,
  });
  if (reading.id != source.id) throw const FormatException('阅读站不能更改书源标识');
  return reading;
}

// Validate only the URL template here. A trailing @js: stage is evaluated
// in the worker and its final URL goes through the ordinary target checks.
String _searchLiteral(String search) {
  if (RegExp(r'^https?://[^/?#]*\{\{', caseSensitive: false).hasMatch(search)) {
    throw const FormatException('搜索站点必须是固定的公网域名');
  }
  final text = search.replaceAll(RegExp(r'\{\{.*?\}\}', dotAll: true), 'test');
  return legadoAddressPart(
    text,
  ).split(RegExp(r'@js:|<js>', caseSensitive: false)).first.trim();
}

Uri _searchSite(Uri base, String search) {
  final address = _searchLiteral(search);
  if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(address)) {
    return base;
  }
  final target = Uri.tryParse(address);
  if (target == null || target.host == base.host) return base;
  final prefix = RegExp(r'^(?:www|m|wap|so|search|api)\.');
  final site = base.host.replaceFirst(prefix, '');
  if (!site.contains('.') || target.host.replaceFirst(prefix, '') != site) {
    return base;
  }
  final safe = legacyBookUri(target, legacyQueryEncoding: true);
  return Uri.parse('${safe.origin}/');
}

BookSource importLegadoFeed(Map raw) {
  if (const {'1', '2'}.contains('${raw['type']}')) {
    throw const FormatException('仅支持文字书和有声书');
  }
  final address = _text(raw['sourceUrl']);
  final endpoint = _endpoint(address);
  final articles = _text(raw['ruleArticles']);
  final content = _map(raw['ruleContent']);
  final kind = switch ('${raw['bookSourceType'] ?? raw['kind'] ?? ''}'
      .toLowerCase()) {
    '1' || 'audio' => 'audio',
    _ => 'text',
  };
  return BookSource.fromJson({
    'name': raw['sourceName'],
    'url': '$endpoint',
    'kind': kind,
    'format': 'feed',
    'group': raw['sourceGroup'],
    'mediaHosts': raw['mediaHosts'],
    'legado': {
      if (kind == 'text') 'concurrentRate': raw['concurrentRate'],
      'search': address,
      if (kind == 'text' &&
          (_text(raw['loginUrl']).isNotEmpty ||
              _text(raw['loginCheckJs']).isNotEmpty))
        'requiresLogin': true,
      if (kind == 'text' && raw['loginUrl'] is String)
        'loginPage': raw['loginUrl'],
      if (kind == 'text' &&
          (_text(raw['injectJs']).isNotEmpty ||
              _text(raw['preloadJs']).isNotEmpty))
        'usesBrowser': true,
      'explore': legadoCategories(
        raw['sortUrl'],
      ).map((category) => category.toJson()).toList(),
      if (kind == 'text' && _text(content['imageStyle']).isNotEmpty)
        'chapterFields': {
          'imageStyle': _text(content['imageStyle']).toUpperCase(),
        },
      'headers': legadoHeaders(raw['header'], endpoint),
      if (kind == 'text') ..._headerRule(raw['header']),
      'library': raw['jsLib'],
      'rules': {
        'articles': articles,
        'articleTitle': _text(raw['ruleTitle']),
        if (_text(raw['rulePubDate']).isNotEmpty)
          'articleDate': _text(raw['rulePubDate']),
        'articleLink': _text(raw['ruleLink']),
        'articleDescription': _text(raw['ruleDescription']),
        'nextArticles': _text(raw['ruleNextPage']),
        'content': content.isEmpty
            ? _text(raw['ruleContent'])
            : _text(content['content']),
        'nextContent': _text(
          raw['nextContentUrl'] ?? content['nextContentUrl'],
        ),
        'replaceContent': _text(content['replaceRegex']),
      },
    },
  });
}

Map<String, String> _modernBookRules(Map raw, {required bool text}) {
  final search = _map(raw['ruleSearch']);
  final explore = _map(raw['ruleExplore']);
  final info = _map(raw['ruleBookInfo']);
  final download = _text(info['downloadUrls']);
  final toc = _map(raw['ruleToc']);
  final content = _map(raw['ruleContent']);
  return {
    ..._listRules('search', search),
    ..._listRules('explore', explore),
    'nextExplore': _text(explore['nextExploreUrl'] ?? explore['nextPageUrl']),
    'infoInit': _text(info['init']),
    if (isStaticBookDownloadRule(download) ||
        text &&
            download.isNotEmpty &&
            !download.toLowerCase().contains('addbookcase'))
      'downloadUrls': download,
    'infoTitle': _text(info['name']),
    'infoAuthor': _text(info['author']),
    'infoDescription': _text(info['intro']),
    'infoCover': _text(info['coverUrl']),
    'infoCategory': _text(info['kind']),
    'infoWordCount': _text(info['wordCount']),
    'infoLatest': _text(info['lastChapter']),
    'infoUpdated': _text(info['updateTime']),
    'toc': _text(info['tocUrl']),
    'chapters': _text(toc['chapterList'] ?? toc['list']),
    'chapterTitle': _text(toc['chapterName']),
    'chapterUrl': _text(toc['chapterUrl']),
    'chapterVolume': _text(toc['isVolume']),
    'nextToc': _text(toc['nextTocUrl']),
    'content': _text(content['content']),
    if (text) 'subContent': _text(content['subContent']),
    'contentBatch': _text(content['contentBatch']),
    'contentWebJs': _text(content['webJs']),
    'nextContent': _text(content['nextContentUrl']),
    'replaceContent': _text(content['replaceRegex']),
  };
}

Map<String, String> _listRules(String prefix, Map group) => {
  '${prefix}List': _text(group['bookList']),
  '${prefix}Title': _text(group['name']),
  '${prefix}Link': _text(group['bookUrl']),
  '${prefix}Author': _text(group['author']),
  '${prefix}Cover': _text(group['coverUrl']),
  '${prefix}Category': _text(group['kind']),
  '${prefix}Description': _text(group['intro']),
  '${prefix}WordCount': _text(group['wordCount']),
  '${prefix}Latest': _text(group['lastChapter']),
  '${prefix}Updated': _text(group['updateTime']),
  '${prefix}Rank': _text(group['rank']),
};

Map<String, String> _oldBookRules(Map raw) => {
  for (final entry in const {
    'searchList': 'ruleSearchList',
    'searchTitle': 'ruleSearchName',
    'searchLink': 'ruleSearchNoteUrl',
    'searchAuthor': 'ruleSearchAuthor',
    'searchDescription': 'ruleSearchIntroduce',
    'searchCover': 'ruleSearchCoverUrl',
    'searchCategory': 'ruleSearchKind',
    'infoTitle': 'ruleBookName',
    'infoAuthor': 'ruleBookAuthor',
    'infoDescription': 'ruleIntroduce',
    'infoCover': 'ruleCoverUrl',
    'infoCategory': 'ruleBookKind',
    'toc': 'ruleChapterUrl',
    'chapters': 'ruleChapterList',
    'chapterTitle': 'ruleChapterName',
    'chapterUrl': 'ruleContentUrl',
    'nextToc': 'ruleChapterUrlNext',
    'content': 'ruleBookContent',
    'nextContent': 'ruleContentUrlNext',
  }.entries)
    entry.key: _oldRule(_text(raw[entry.value])),
};

Map _map(Object? raw) {
  if (raw is Map) return raw;
  if (raw is String &&
      raw.trimLeft().startsWith('{') &&
      !raw.trimLeft().startsWith('{{')) {
    try {
      final parsed = decodeLegadoJson(raw);
      if (parsed is Map) return parsed;
    } on FormatException {
      return const {};
    }
  }
  return const {};
}

String _text(Object? raw) => raw is String ? raw.trim() : '';

// A few legacy exports use an annotated site name as the source key.
// Recover only when an independently declared, literal search URL agrees
// on the exact hostname. Keep the original label for identity.
String _cleanSourceLabel(String key, String search) {
  if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(key)) return key;
  final site = RegExp(
    r'^https?://([a-z0-9.-]+)(?:/|\?|$)',
    caseSensitive: false,
  ).firstMatch(search);
  if (site == null) return key;
  final expected = site[1]!;
  final name = key.substring(key.indexOf('://') + 3);
  if (!name.toLowerCase().startsWith(expected.toLowerCase())) return key;
  final tail = name.substring(expected.length);
  if (!RegExp(r'^(?:[^\x00-\x7f]{1,12}|-By [A-Za-z ]{1,32})$').hasMatch(tail)) {
    return key;
  }
  return '${key.split('://').first}://$expected#${Uri.encodeComponent(tail)}';
}

Uri? _declaredEndpoint(String value) {
  if (value.startsWith('[图片]http://') || value.startsWith('[图片]https://')) {
    return Uri.tryParse(value.substring(4));
  }
  if (value.contains('://')) return Uri.parse(value);
  if (RegExp(
    r'^[a-z0-9-]+(?:\.[a-z0-9-]+)+(?:[/?#]|$)',
    caseSensitive: false,
  ).hasMatch(value)) {
    return Uri.tryParse('https://$value');
  }
  return null;
}

Uri _endpoint(Object? raw) {
  final value = legadoAddressPart(_text(raw));
  final uri = _declaredEndpoint(
    value.replaceAll(RegExp(r'\{\{.*?\}\}'), 'test'),
  );
  if (uri != null) return legacyBookUri(uri);
  throw const FormatException('缺少可验证的公网 HTTPS 来源地址');
}

String _sourceKey(String raw, Uri? declared, Uri endpoint) {
  if (declared == null) return 'alias:${endpoint.host}:$raw';
  final path = endpoint.path == '/' ? '' : endpoint.path;
  final query = endpoint.hasQuery ? '?${endpoint.query}' : '';
  final fragment = declared.hasFragment ? '#${declared.fragment}' : '';
  if (path.isEmpty && query.isEmpty && fragment.isEmpty) return '';
  return '${endpoint.host.replaceFirst(RegExp(r'^www\.'), '')}$path$query$fragment';
}

String _oldUrl(String value, {bool discovery = false}) {
  var url = value
      .replaceAll('{,_searchPage}', '<,{{page}}>')
      .replaceAll('_searchPage', '{{page}}')
      .replaceAll(RegExp(r'\bsearchKey\b(?!\s*=)'), '{{key}}');
  if (discovery) return url;
  final post = RegExp(r'@([\w.-]+=[\s\S]*)$').firstMatch(url);
  if (post != null) {
    final body = post[1]!;
    url =
        '${url.substring(0, post.start)},${jsonEncode({'method': 'POST', 'body': body})}';
  }
  return url;
}

String _oldRule(String value) {
  final match = RegExp(
    r'^(.*?@\w+|\w+)#([^#].*)$',
    dotAll: true,
  ).firstMatch(value);
  return match == null
      ? value
      : '${match[1]}##${match[2]!.replaceFirst('#', '##')}';
}

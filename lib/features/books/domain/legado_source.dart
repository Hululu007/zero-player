import 'legado_chapter_site.dart';

final class LegadoCategory {
  const LegadoCategory(this.title, this.address, {this.group = ''});

  final String title, address, group;

  bool get paginated => RegExp(
    r'\{\{[^}]*\bpage\b|<[^<>]*,[^<>]*>|(?:@js:|<js>)[\s\S]*\bpage\b',
    caseSensitive: false,
  ).hasMatch(address);

  Object toJson() => title.isEmpty && group.isEmpty
      ? address
      : {'title': title, 'url': address, if (group.isNotEmpty) 'group': group};
}

/// A finite choice returned by an explore script. No remote action code is
/// retained or evaluated by the picker.
final class LegadoExploreChoice {
  const LegadoExploreChoice(this.title, this.values, this.selected);
  final String title, selected;
  final List<String> values;

  static String? text(Object? value) {
    if (value is! String ||
        value.isEmpty ||
        value.length > 80 ||
        value != value.trim() ||
        RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]').hasMatch(value)) {
      return null;
    }
    return value;
  }

  static LegadoExploreChoice? parse(Map item, Map<String, String> info) {
    if (!const {'select', 'toggle', 'switch'}.contains(item['type'])) {
      return null;
    }
    final title = text(item['title']);
    final raw = item['chars'];
    final action = item['action']?.toString().trim() ?? '';
    if (title == null ||
        const {
          'save',
          '__proto__',
          'prototype',
          'constructor',
        }.contains(title) ||
        raw is! List ||
        raw.isEmpty ||
        raw.length > 64 ||
        action.isNotEmpty &&
            !RegExp(
              r'^(?:java|source)\s*\.\s*refreshExplore\s*\(\s*\)\s*;?$',
            ).hasMatch(action)) {
      return null;
    }
    final values = raw.map(text).whereType<String>().toSet();
    if (values.isEmpty) return null;
    final selected = [
      info[title],
      item['default'],
      values.first,
    ].whereType<String>().firstWhere(values.contains);
    return LegadoExploreChoice(title, List.unmodifiable(values), selected);
  }
}

/// The subset of the original source that participates in book and feed requests.
final class LegadoSource {
  LegadoSource.fromJson(Map data)
    : search = _string(data['search'], 64 * 1024),
      concurrentRate = parseRate(data['concurrentRate']),
      originalHost = _string(data['originalHost'], 253),
      separateReading = data['separateReading'] == true,
      requiresLogin = data['requiresLogin'] == true,
      loginPage = data['loginPage'] is String
          ? Uri.tryParse(data['loginPage'] as String)
          : null,
      usesBrowser = data['usesBrowser'] == true,
      webFile = data['webFile'] == true,
      directOnly = data['directOnly'] == true,
      library = _string(data['library'], 256 * 1024),
      comment = _string(data['comment'], 64 * 1024),
      categories = readCategories(data['explore']),
      enabledExplore = data['enabledExplore'] != false,
      enabledCookieJar = data['enabledCookieJar'] == true,
      bookUrlPattern = _string(data['bookUrlPattern'], 4096),
      chapterFields = _strings(data['chapterFields'], 9, 64 * 1024),
      rules = _strings(data['rules'], 48, 64 * 1024),
      headers = _strings(data['headers'], 8, 1024),
      headerScript = _publicHeaderScript(data['headerScript']) {
    skippedHeader =
        data['skippedHeader'] == true ||
        data['headerScript'] != null && headerScript.isEmpty;
  }

  final String search, library, comment, bookUrlPattern, headerScript;
  late final bool skippedHeader;

  // Do not persist a login or device header program just to recover one
  // public field. Evaluation also filters the result independently.
  static final _privateHeader = RegExp(
    r'passw|passwd|\bpwd\b|cookie|session|credential|authorization|secret|token|login|api[_-]?key|qimei|\bguid\b|device[_-]?id|\bsign(?:ature)?\b',
    caseSensitive: false,
  );

  static String _publicHeaderScript(Object? value) {
    if (value is! String ||
        value.length > 64 * 1024 ||
        value.contains('\x00') ||
        _privateHeader.hasMatch(value)) {
      return '';
    }
    return value.trim();
  }

  final bool enabledExplore, requiresLogin, usesBrowser, directOnly;
  final Uri? loginPage;
  final String originalHost;
  final bool separateReading, webFile;

  // Some older text exports put download mirrors in ruleToc and leave
  // ruleContent blank. Never infer a download from a missing field alone.
  static bool hasFileIndex(Map<String, String> rules) =>
      (rules['content'] ?? '').isEmpty &&
      (rules['downloadUrls'] ?? '').isEmpty &&
      (rules['chapters'] ?? '').isNotEmpty &&
      (rules['chapterUrl'] ?? '').isNotEmpty &&
      (rules['chapterTitle'] ?? '').isNotEmpty &&
      (RegExp(r'地址栏下载|下载地址|下载链接').hasMatch(rules['chapterTitle']!) ||
          RegExp(
            r'\bdownfile\b',
            caseSensitive: false,
          ).hasMatch(rules['chapters']!) ||
          RegExp(
            r'下载小说|\bdownload\b',
            caseSensitive: false,
          ).hasMatch(rules['toc'] ?? ''));
  late final bool fileIndex = webFile && hasFileIndex(rules);

  // Require independent literal book and TOC declarations. A leading script
  // may compute an ID, but its code and its return value never supply a host.
  static final _readingAddress = RegExp(
    r'^https?://([a-z0-9.-]+)(?::443)?/',
    caseSensitive: false,
  );

  static String? _readingHost(String? value) {
    if (value == null) return null;
    var text = value.trim();
    if (text.toLowerCase().startsWith('<js>')) {
      final close = RegExp(r'</js>', caseSensitive: false).firstMatch(text);
      if (close == null) return null;
      text = text.substring(close.end).trimLeft();
    }
    return _readingAddress.firstMatch(text)?[1]?.toLowerCase();
  }

  late final _chapterTemplate = LegadoChapterSite.parse(
    rules['chapterUrl'] ?? '',
  );
  late final LegadoChapterSite? chapterSite =
      separateReading && _chapterTemplate?.origin != fixedReadingSite
      ? _chapterTemplate
      : null;

  Uri? get fixedReadingSite {
    final host = _readingHost(rules['searchLink']);
    if (host == null || host != _readingHost(rules['toc'])) return null;
    final chapter = _readingHost(rules['chapterUrl']);
    if (chapter != null &&
        chapter != host &&
        (_chapterTemplate == null || _chapterTemplate.origin.host != chapter)) {
      return null;
    }
    return Uri.tryParse('https://$host/');
  }

  final ({int count, int milliseconds})? concurrentRate;

  static ({int count, int milliseconds})? parseRate(Object? raw) {
    if (raw is! String && raw is! int) return null;
    final value = '$raw'.trim();
    if (value.length > 32) return null;
    final parts = value.split('/');
    if (parts.length > 2) return null;
    final count = parts.length == 1
        ? 1
        : int.tryParse(parts.first.trim(), radix: 10);
    final ms = int.tryParse(parts.last.trim(), radix: 10);
    if (count == null ||
        count <= 0 ||
        count > 0x7fffffff ||
        ms == null ||
        ms <= 0 ||
        ms > 0x7fffffff) {
      return null;
    }
    return (count: count, milliseconds: ms);
  }

  // Search scripts in some exports first inspect the response and then
  // return that same URL. A POST in another rule never grants this capability.
  late final bool scriptedSearchPost =
      _script.hasMatch(search) &&
      (_post.hasMatch(search) || _scriptPost.hasMatch(search));
  late final bool readsSearchPost =
      scriptedSearchPost && _scriptPost.hasMatch(search);
  late final bool declaresSearchForm = _post.hasMatch(search);

  static final _scriptPost = RegExp(r'\bjava\s*\.\s*post\s*\(');
  static final _literalSearch = RegExp(
    r"""^(?:@js:|<js>)\s*(?:(?:var|let|const)\s+)?url\s*=\s*["'](https?://[a-z0-9.-]+/[\w./-]+)(?:[,?'"])""",
    caseSensitive: false,
  );

  // Only a literal search operation with its own result mapping can be
  // separated from a book site. Never infer a host from a script, a result,
  // a redirect, or an option supplied by a downloaded page.
  static final _fixedSearch = RegExp(
    r'^https?://[a-z0-9.-]+(?::443)?/(?:[\w./~=-]|\{\{(?:key|page)\}\})*(?=\?|,\s*\{|$)',
    caseSensitive: false,
  );
  Uri? declaredSearch(Uri site) {
    if ((originalHost.isNotEmpty && !separateReading) ||
        !(rules['searchList']?.isNotEmpty ?? false) ||
        !(rules['searchTitle']?.isNotEmpty ?? false) ||
        !(rules['searchLink']?.isNotEmpty ?? false) ||
        !RegExp(
          r'\{\{\s*(?:key|(?:java\.encodeURI|encodeURIComponent)\(key\))\s*\}\}',
        ).hasMatch(search)) {
      return null;
    }
    final literal = _fixedSearch.firstMatch(search)?[0];
    if (literal == null ||
        literal.contains('/../') ||
        literal.contains('/./') ||
        literal.endsWith('/..') ||
        literal.endsWith('/.')) {
      return null;
    }
    final target = Uri.tryParse(literal);
    if (target == null ||
        target.host == site.host ||
        (target.scheme == 'http' && target.port != 80)) {
      return null;
    }
    return target.replace(scheme: 'https', port: 443);
  }

  /// An alternate search endpoint must be a literal www/mobile counterpart
  /// with a fixed path. This never extends the allowed book or media hosts.
  Uri? alternateSearch(Uri site) {
    final literal = _literalSearch.firstMatch(search)?[1];
    if (literal == null || originalHost.isNotEmpty) return null;
    final url = Uri.tryParse(literal);
    if (url == null || url.path == '/' || url.host == site.host) return null;
    final pair = RegExp(r'^(www|m)\.([a-z0-9-]+\..+)$').firstMatch(site.host);
    if (pair == null) return null;
    final other = pair[1] == 'www' ? 'm' : 'www';
    if (url.host != '$other.${pair[2]}') return null;
    return url.replace(scheme: 'https', port: 443);
  }

  // Only declared calls can acquire these capabilities. Dynamic access via
  // a property alias never expands the permission of an ordinary script.
  Iterable<String> get _code => [
    search,
    ...explore,
    ...evaluationRules.values,
    library,
  ];
  late final bool adjustsRate =
      concurrentRate != null &&
      _code.any(RegExp(r'\bsource\s*\.\s*putConcurrent\s*\(').hasMatch);
  late final bool usesFonts = _code.any(
    RegExp(
      r'\bjava\s*\.\s*(?:queryTTF|queryBase64TTF|replaceFont)\s*\(',
    ).hasMatch,
  );
  late final bool usesZip = _code.any(
    RegExp(r'\bjava\s*\.\s*getZip(?:String|ByteArray)Content\s*\(').hasMatch,
  );
  late final bool usesJavaValues = _code.any(
    RegExp(
      r'\b(?:JavaImporter\b|Packages\.(?:java\.lang\.String|java\.util\.UUID|javax\.crypto|cn\.hutool\.core\.util\.ZipUtil))',
    ).hasMatch,
  );
  late final bool usesRuleCipher =
      usesJavaValues ||
      _code.any(
        RegExp(
          r'\bjava\s*\.\s*(?:createSymmetricCrypto|(?:aes|des|tripleDES)\w*|HMac(?:Hex|Base64))\s*\(',
        ).hasMatch,
      );
  late final bool usesAjaxAll = _code.any(
    RegExp(r'\bjava\s*\.\s*ajaxAll\s*\(').hasMatch,
  );
  late final bool readsResponses =
      usesAjaxAll ||
      _code.any(
        RegExp(
          r'\bjava\s*\.\s*(?:(?:head|connect|post)\s*\(|get\s*\([^;\n)]*,)',
        ).hasMatch,
      );
  // Only a list selector and the page address can contribute to the next
  // request. Per-book fields run with private copies of these variables.
  static final _writesBindings = RegExp(
    r'\bjava\s*\.\s*put\s*\(|@put:',
    caseSensitive: false,
  );
  late final bool sharesSearchList =
      LegadoCategory('', search).paginated &&
      [rules['searchList'] ?? '', library].any(_writesBindings.hasMatch);
  late final bool sharesExplore =
      categories.isNotEmpty &&
      [
        ...explore,
        library,
        (rules['exploreList'] ?? '').isEmpty
            ? rules['searchList'] ?? ''
            : rules['exploreList']!,
        rules['nextExplore'] ?? '',
      ].any(_writesBindings.hasMatch);
  late final bool sharesSearch =
      sharesSearchList ||
      LegadoCategory('', search).paginated &&
          [
            search,
            library,
          ].any(RegExp(r'\b(?:java|cache)\s*\.\s*put\s*\(').hasMatch);
  // Only these pre-update scripts need to run before opening the book page.
  // A matching name by itself never starts a search.
  late final bool rechecksBook =
      (evaluationRules['preUpdateJs'] ?? '').isNotEmpty &&
      [
        evaluationRules['preUpdateJs']!,
        library,
      ].any(RegExp(r'\breGetBook\b').hasMatch);

  late final bool readsNavigation =
      [
        library,
        for (final key in const [
          'content',
          'subContent',
          'nextContent',
          'replaceContent',
          'contentTitle',
        ])
          evaluationRules[key] ?? '',
      ].any(
        RegExp(
          r'\bnextChapterUrl\b|\bbook\s*\.\s*(?:tocUrl|getTocUrl)\b',
        ).hasMatch,
      );
  late final bool usesExploreChoices = [...explore, library].any(
    RegExp(
      r'\binfoMap\b|\b(?:java|source)\s*\.\s*refreshExplore\s*\(',
    ).hasMatch,
  );
  // Fields run once per result. The selector for the whole page and the
  // next-page rule have their own request path and must not grant this one.
  static final _rowField = RegExp(
    r'^(search|explore)(?:Title|Link|Author|Cover|Category|Description|Latest|WordCount|Updated|Rank)$',
  );
  static final _rowAjax = RegExp(r'\bjava\s*\.\s*ajax\s*\(');
  late final Set<String> listRequests = Set.unmodifiable({
    for (final field in rules.entries)
      if (_rowField.hasMatch(field.key) && _rowAjax.hasMatch(field.value))
        field.key.startsWith('search') ? 'search' : 'explore',
  });

  late final bool walksCatalog = () {
    final rule = rules['chapters'] ?? '';
    return RegExp(r'\bjava\s*\.\s*ajax\s*\(').hasMatch(rule) &&
        RegExp(r'\b(?:while|for)\s*\(').hasMatch(rule);
  }();
  late final bool usesBookState = _code.any(
    RegExp(
      r'''\bbook\s*\.\s*(?:customIntro\b|(?:upCustomIntro|getCustomIntro|setCustomIntro|getDisplayIntro|putCustomVariable|getCustomVariable)\s*\(|(?:put|get)Variable\s*\(\s*["']custom["'])''',
    ).hasMatch,
  );
  late final bool usesCache = _code.any(
    RegExp(
      r'\bcache\s*\.\s*(?:put(?:Memory|File)?|get(?:FromMemory|File|Int|Long|Float|Double)?|delete(?:Memory)?)\s*\(',
    ).hasMatch,
  );
  late final bool sharesVariable = _code.any(
    RegExp(r'\bsource\s*\.\s*(?:set|get)Variable\s*\(').hasMatch,
  );

  late final bool asksBrowser = _code.any(
    RegExp(r'\bjava\s*\.\s*startBrowser(?:Await)?\s*\(').hasMatch,
  );
  late final bool callsWebView = _code.any(
    RegExp(r'\bjava\s*\.\s*webView\s*\(').hasMatch,
  );
  late final bool callsWebSource = _code.any(
    RegExp(r'\bjava\s*\.\s*webViewGetSource\s*\(').hasMatch,
  );
  late final bool callsWebNavigation = _code.any(
    RegExp(r'\bjava\s*\.\s*webViewGetOverrideUrl\s*\(').hasMatch,
  );
  bool get watchesWebAddresses => callsWebSource || callsWebNavigation;

  static bool declaresWebView(String value) =>
      _web.hasMatch(value.replaceAll(r'\"', '"').replaceAll(r"\'", "'"));

  String get chapterResourcePattern => chapterFields['sourceRegex'] ?? '';

  Iterable<String> get urlRules sync* {
    yield search;
    yield* explore;
    for (final key in const [
      'searchLink',
      'exploreLink',
      'toc',
      'chapterUrl',
      'nextToc',
      'nextContent',
      'nextExplore',
      'nextArticles',
      'articleLink',
    ]) {
      final rule = rules[key];
      if (rule != null) yield rule;
    }
  }

  static final _urlScript = RegExp(
    r"""[,{]\s*["']?(?:js|bodyJs)["']?\s*:\s*["']""",
  );
  static bool declaresUrlScript(String rule) => _urlScript.hasMatch(rule);
  late final bool usesUrlScripts = urlRules.any(declaresUrlScript);

  late final bool usesWebJsRules = evaluationRules.values.any(
    RegExp(r'@webjs:', caseSensitive: false).hasMatch,
  );

  bool get requestsRendering =>
      usesWebJsRules || requestsWebView || watchesWebAddresses;

  late final bool requestsWebView =
      callsWebView ||
      [
        search,
        ...explore,
        ...evaluationRules.values,
        library,
      ].any(declaresWebView);

  late final List<String> cautions = List.unmodifiable(_cautions());
  Iterable<String> _cautions() sync* {
    if (concurrentRate case final rate?) {
      yield '每 ${rate.milliseconds} 毫秒最多请求 ${rate.count} 次，连续下载时可能需要等待';
    }
    if (adjustsRate) yield '经确认的脚本可以在此限制内调整当前书源的请求频率';
    if (separateReading) {
      yield '原书源标识为 $originalHost，搜索和阅读使用不同的站点';
    } else if (originalHost.isNotEmpty) {
      yield '书源声明的是 $originalHost，本渠道仅访问搜索站点';
    }
    if (directOnly) yield '只支持在搜索框粘贴本站作品链接';
    if (requiresLogin) yield '含登录配置，仅尝试公开内容，不会自动登录';
    final code = [search, ...explore, ...evaluationRules.values, library];
    if (headerScript.isNotEmpty) {
      yield '会在隔离环境中运行请求头脚本，仅允许设置本站的公开请求头，不读取登录状态。脚本出错时使用默认请求头';
    } else if (skippedHeader) {
      yield '已忽略可能涉及登录、签名、设备标识或格式异常的请求头脚本，部分页面可能无法加载';
    }
    if (usesUrlScripts) {
      yield '书源脚本可在请求前调整本站地址，或在解析前处理返回的文字。地址仍受站点限制';
    }
    if (usesFonts) {
      yield '脚本可读取内嵌或本站的 TrueType 字体，用字形匹配还原正文。单份最多 1 MiB，匹配结果可能有误';
    }
    if (requestsWebView && chapterResourcePattern.isNotEmpty) {
      yield '章节网页可把符合规则的本站公开资源地址交给正文脚本';
    }
    if (usesZip) {
      yield '脚本可读取本站 ZIP 中的指定文件。压缩包最多 1 MiB，条目只在内存解压，不执行其中的文件';
    }
    if (usesJavaValues) {
      yield '脚本使用旧版 Java 字符串和字节转换写法，仅支持内置函数，无法访问设备上的 Java 类';
    }
    if (usesRuleCipher) {
      yield '脚本会使用书源提供的参数，在本地转换搜索、目录或正文数据。参数无效时可能无法读取';
    }
    if (usesAjaxAll) yield '脚本可一次批量读取本站最多 20 个页面，最多同时请求 3 个页面';
    if (readsResponses) {
      yield '脚本可向本站发送 GET 或 HEAD 请求，读取状态码、本站跳转地址和内容类型';
    }
    if (sharesSearch) yield '翻页时会在内存中复用同一次搜索的脚本变量';
    if (sharesExplore) yield '发现页翻页时会在内存中保留当前分类的脚本变量';
    if (readsNavigation) {
      yield '正文脚本可在本次阅读中读取本站目录和下一章的公开地址，末章用首章地址判断分页结束';
    }
    if (usesExploreChoices) {
      yield '书源可在本机记住发现页的筛选选项，切换后会重新加载分类';
    }
    if (listRequests.isNotEmpty) {
      yield '搜索或发现时，脚本会逐本访问本站公开页面，补充作者、最新章节等信息。每页最多读取 20 个地址，同时最多 3 个，合计最多 3 MB';
    }
    if (walksCatalog) {
      yield '目录脚本可按顺序读取本站公开页面。每次解析最多请求 12 页，合计不超过 3 MB';
    }
    if (usesBookState) {
      yield '允许此书源按书籍在本机保存自定义简介和解析变量，用于后续目录和正文解析';
    }
    if (usesCache) {
      yield '书源可在本机缓存搜索、分类和阅读数据。仅此书源可读，停用或替换后失效';
    }
    if (sharesVariable) {
      yield '脚本可在内存中暂存一项数据，供本书源后续搜索和阅读时使用';
    }
    if (asksBrowser) {
      yield '书源可能请求打开本站网页。每次都由你确认，浏览器的登录状态不会传给书源';
    }
    if (watchesWebAddresses) {
      yield '网页脚本可识别本站的公开资源或跳转地址，并交给书源规则继续读取。不会自动打开浏览器';
    }
    if (usesWebJsRules) {
      yield '网页规则会把选中的字段交给当前页面脚本处理，页面可在本站发起读取请求';
    }
    if (callsWebView) {
      yield '书源可在后台解析本站网页或规则提供的 HTML，不会读取浏览器的登录状态';
    }
    if (requestsRendering) {
      yield '会在隔离环境运行网页脚本，并可能从本站读取脚本和数据。需要登录或交互验证的页面可能无法加载';
    } else if (usesBrowser) {
      yield '部分请求需要浏览器，静态解析可能不完整';
    }
    if (webFile) {
      if (fileIndex) yield '此书源的目录列出下载地址，可能需要先打开本站的下载列表';
      yield '文件书源会在打开或刷新目录时依次尝试最多 4 个本站文件，每个最多 16 MiB。支持 TXT 和 EPUB 文字，离线保存仍需选择下载';
    } else if ((rules['downloadUrls'] ?? '').isNotEmpty) {
      yield '选择优先整本下载 TXT 时，下载规则可读取本站页面，依次尝试最多 4 个本站文件。核对目录失败时会逐章补齐';
    }
    if (!webFile && (rules['subContent'] ?? '').isNotEmpty) {
      yield '逐章阅读和下载时会从章节首页提取附言等补充内容，随正文一起显示和保存';
    } else if (!webFile && (rules['contentBatch'] ?? '').isNotEmpty) {
      yield '下载时会执行批量正文脚本，可向本站请求多章内容，缺少的章节会逐章补齐';
    }
    if (chapterFields.containsKey('formatJs')) yield '使用脚本整理目录标题';
    if (library.isNotEmpty ||
        chapterFields.containsKey('preUpdateJs') ||
        rules.containsKey('preUpdateJs') ||
        code.any(_script.hasMatch)) {
      yield '在隔离环境执行书源脚本，可能请求本站的其他页面';
    }
    if (scriptedSearchPost) {
      yield '搜索脚本可以向搜索站点提交查询表单或 JSON 数据';
      if (readsSearchPost) {
        yield '搜索脚本可读取本站表单的公开响应信息和跳转地址，并据此拼接搜索结果页。不会向脚本提供 Cookie 和认证头';
      } else if (readsResponses) {
        yield '提交后可在本站打开一次跳转的结果页，不会重复提交表单';
      }
    } else if (code.any(_post.hasMatch)) {
      yield '会向本站提交查询或表单数据';
    }
  }

  static final _script = RegExp(
    r'@js:|<js>|\{\{[^{}]*(?:\(|java\.|source\.|cache\.)',
    caseSensitive: false,
  );
  static final _post = RegExp(
    r"""["']?method["']?\s*:\s*["']?post\b""",
    caseSensitive: false,
  );
  static final _web = RegExp(
    r"""["']?webView["']?\s*:\s*["'“]?(?:true|1)""",
    caseSensitive: false,
  );

  // This is an upstream hint, never user consent.
  final bool enabledCookieJar;
  final List<LegadoCategory> categories;
  final Map<String, String> rules, headers, chapterFields;
  Map<String, String> get evaluationRules => chapterFields.isEmpty
      ? rules
      : {
          ...rules,
          for (final key in const [
            'contentTitle',
            'chapterVip',
            'chapterPaid',
            'chapterUpdated',
            'preUpdateJs',
            'formatJs',
          ])
            if (chapterFields.containsKey(key)) key: chapterFields[key]!,
        };

  Iterable<String> get explore =>
      categories.map((category) => category.address);

  Map<String, Object> toJson() => {
    if (concurrentRate case final rate?)
      'concurrentRate': rate.count == 1
          ? '${rate.milliseconds}'
          : '${rate.count}/${rate.milliseconds}',
    if (originalHost.isNotEmpty) 'originalHost': originalHost,
    if (separateReading) 'separateReading': true,
    if (requiresLogin) 'requiresLogin': true,
    if (loginPage != null) 'loginPage': loginPage.toString(),
    if (usesBrowser) 'usesBrowser': true,
    if (webFile) 'webFile': true,
    if (directOnly) 'directOnly': true,
    if (search.isNotEmpty) 'search': search,
    if (library.isNotEmpty) 'library': library,
    if (comment.isNotEmpty) 'comment': comment,
    if (categories.isNotEmpty)
      'explore': categories.map((category) => category.toJson()).toList(),
    if (!enabledExplore) 'enabledExplore': false,
    if (enabledCookieJar) 'enabledCookieJar': true,
    if (bookUrlPattern.isNotEmpty) 'bookUrlPattern': bookUrlPattern,
    if (chapterFields.isNotEmpty) 'chapterFields': chapterFields,
    'rules': rules,
    if (headers.isNotEmpty) 'headers': headers,
    if (headerScript.isNotEmpty) 'headerScript': headerScript,
    if (skippedHeader) 'skippedHeader': true,
  };

  static String _string(Object? value, int limit) {
    if (value == null) return '';
    if (value is! String || value.length > limit || value.contains('\x00')) {
      throw const FormatException('Legado 规则超过大小限制或格式无效');
    }
    return value.trim();
  }

  static List<LegadoCategory> readCategories(Object? input) {
    if (input == null) return const [];
    if (input is! List || input.length > 512) {
      throw const FormatException('Legado 发现分类数量无效');
    }
    return List.unmodifiable(
      input.map((item) {
        if (item is Map) {
          return LegadoCategory(
            _string(item['title'], 160),
            _string(item['url'], 64 * 1024),
            group: _string(item['group'], 160),
          );
        }
        return LegadoCategory('', _string(item, 64 * 1024));
      }),
    );
  }

  static Map<String, String> _strings(Object? raw, int count, int length) {
    if (raw == null) return const {};
    if (raw is! Map ||
        raw.length > count ||
        raw.keys.any((key) => key is! String)) {
      throw const FormatException('Legado 规则集合无效');
    }
    return Map.unmodifiable({
      for (final entry in raw.entries)
        entry.key as String: _string(entry.value, length),
    });
  }
}

/// Only small scalar rule variables travel with a result. Never put engine
/// objects, authentication state, or a copy of the document on the shelf.
Map<String, String> legadoVariables(Object? raw) {
  if (raw is! Map || raw.isEmpty) return const {};
  final result = <String, String>{};
  var remaining = 8192;
  for (final entry in raw.entries.take(64)) {
    final key = entry.key, value = entry.value;
    if (key is! String ||
        key.isEmpty ||
        key.length > 128 ||
        value is! String ||
        value.length > 4096 ||
        _sensitive.hasMatch(key) ||
        value.contains('\x00')) {
      continue;
    }
    remaining -= key.length + value.length;
    if (remaining < 0) throw const FormatException('书源变量过长');
    result[key] = value;
  }
  return Map.unmodifiable(result);
}

final _sensitive = RegExp(
  r'cookie|token|password|authorization|secret|session|login|api[_-]?key',
  caseSensitive: false,
);

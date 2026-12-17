import 'dart:convert';

import '../../../../core/network/document_client.dart';
import '../../../../core/network/gbk_search_path.dart';
import '../../domain/book.dart';
import 'legado_request.dart';

/// Lives for one keyword and page. Nothing is shared with other searches,
/// saved books, discovery, content requests or the browser.
final class LegadoSearchSession {
  LegadoSearchSession(this.source, this.authorize);

  final BookSource source;
  final void Function(BookSource)? authorize;
  final _loaded = <(DocumentProbe?, String), Document>{};
  // Templated search paths are valid only for the exact request rendered
  // from this source in this search. They do not create a host-wide grant.
  final _rendered = <LegadoRequest, ({BookSource site, GbkSearchPath? path})>{};
  // A form can redirect to a GET of the very same URL. Comparing URIs
  // alone would incorrectly keep the original POST on the resulting book.
  final _redirected = <String>{};
  void markRedirect(LegadoRequest request) =>
      _redirected.add(request.targetKey);
  String resultReference(LegadoRequest request, Document document) =>
      document.uri != request.uri || _redirected.contains(request.targetKey)
      ? ''
      : request.reference;

  bool canOpenResult(LegadoRequest request, bool Function(Uri) approved) {
    if (!source.supportsLegadoSearchRedirect ||
        request.form == null && request.json == null ||
        request.zip ||
        _visible(source, request.uri, approved) == null) {
      return false;
    }
    try {
      _checkFields(request.json ?? request.form);
      return true;
    } on FormatException {
      return false;
    }
  }

  // Jsoup java.post observes the first response, unlike java.connect.
  // A captured 30x must never be returned as a book or trigger another POST.
  LegadoRequest? _inspected;
  bool inspecting(LegadoRequest request) => identical(_inspected, request);
  bool Function(Uri)? _resultAllowed;
  bool get hasPostLocation => _resultAllowed != null;

  void beginPost(LegadoRequest request, bool Function(Uri) approved) {
    if (!source.needsSearchReview ||
        source.legado?.readsSearchPost != true ||
        authorize == null ||
        _submitted != null ||
        request.form == null && request.json == null ||
        request.zip ||
        request.web != null ||
        request.bodyScript.isNotEmpty ||
        _visible(source, request.uri, approved) == null) {
      throw const FormatException('仅允许已确认的搜索脚本向本站提交一份表单');
    }
    _inspected = request;
  }

  void expectPostResult(bool Function(Uri) approved) {
    _resultAllowed = approved;
  }

  void checkPostResult(Uri uri) {
    final check = _resultAllowed;
    if (check == null) return;
    authorize?.call(source);
    if (_visible(source, uri, check) == null) {
      throw const FormatException('搜索脚本只能读取本站公开结果页');
    }
  }

  String? _submitted;
  BookSource? _alternate;

  BookSource _site(Uri target) {
    if (target.host == source.endpoint.host) return source;
    target = legacyBookUri(target, legacyQueryEncoding: true);
    final fixed = source.alternateLegadoSearch;
    if (fixed == null ||
        target.host != fixed.host ||
        target.path != fixed.path) {
      throw const FormatException('搜索地址与已确认的站点或路径不符');
    }
    // A separate, single-host client. Keep the original source for parsing
    // books, detail URLs, chapters and covers. No media or redirect grant.
    return _alternate ??= BookSource.fromJson({
      ...source.toJson(),
      'url': '${fixed.origin}/',
      'sourceKey': '',
      'mediaHosts': const <String>[],
      if (source.legado!.separateReading)
        'legado': source.legado!.toJson()..remove('separateReading'),
    });
  }

  LegadoRequest parse(
    String rule,
    String query,
    int page, {
    String Function(String)? evaluate,
    LegadoUrlRewrite? rewrite,
  }) {
    final base = source.endpoint;
    final target = base.resolve(legadoAddressPart(rule));
    final site = _site(target);
    final fixed = source.declaredLegadoSearch;
    final separate = !identical(site, source) && fixed != null;
    final template = separate ? fixed.pathSegments : const <String>[];
    final expected = [
      for (final part in template)
        part.replaceAllMapped(
          RegExp(r'\{\{(key|page)\}\}'),
          (m) => m[1] == 'key' ? query : '$page',
        ),
    ];
    for (final part in expected) {
      if (part.contains('/') ||
          part.contains(r'\') ||
          part == '.' ||
          part == '..') {
        throw const FormatException('搜索路径不符合已确认的模板');
      }
    }
    GbkSearchPath? path;
    final request = LegadoRequest.parse(
      site,
      base,
      rule,
      key: query,
      page: page,
      evaluate: evaluate,
      rewrite: rewrite,
      resolveGbkSearchPath: template.any((part) => part.contains('{{key}}'))
          ? (uri) {
              final checked = GbkSearchPath(uri, '/${expected.join('/')}');
              path = checked;
              return checked.run(() => site.requestTarget(uri));
            }
          : null,
    );
    if (separate) {
      if (request.uri.origin != fixed.origin) {
        throw const FormatException('搜索地址不符合已确认的模板');
      }
      if (path == null) {
        final segments = request.uri.pathSegments;
        if (expected.length != segments.length ||
            expected.indexed.any((entry) => segments[entry.$1] != entry.$2)) {
          throw const FormatException('搜索路径不符合已确认的模板');
        }
      }
      _rendered[request] = (site: site, path: path);
    } else {
      _site(request.uri);
    }
    return request;
  }

  Future<Document> load(
    LegadoRequest request,
    Future<Document> Function(BookSource site) fetch, {
    required bool helper,
    DocumentProbe? probe,
  }) async {
    final path = _rendered[request]?.path;
    Future<Document> load() =>
        _load(request, fetch, helper: helper, probe: probe);
    return path == null ? load() : path.run(load);
  }

  Future<Document> _load(
    LegadoRequest request,
    Future<Document> Function(BookSource site) fetch, {
    required bool helper,
    DocumentProbe? probe,
  }) async {
    final site = _rendered[request]?.site ?? _site(request.uri);
    site.requestTarget(request.uri);
    final post = request.form != null || request.json != null;
    final separate = !identical(site, source);
    if (separate && source.declaredLegadoSearch != null) {
      if (helper || !_rendered.containsKey(request)) {
        throw const FormatException('独立搜索站点仅用于书名查询');
      }
      for (final field in request.uri.query.split('&')) {
        try {
          final name = Uri.decodeQueryComponent(field.split('=').first);
          if (_sensitive.hasMatch(name)) {
            throw const FormatException('搜索地址不能含有登录或凭据字段');
          }
        } on ArgumentError {
          throw const FormatException('搜索参数编码无效');
        }
      }
    }
    if (helper && post && source.legado?.scriptedSearchPost != true) {
      throw const FormatException('书源没有声明搜索表单');
    }
    if (!identical(site, source) || post && source.needsSearchReview) {
      final check = authorize;
      if (check == null) throw const FormatException('请先确认搜索站点和提交方式');
      check(site);
    }
    if (post && source.needsSearchReview) {
      _checkFields(request.json ?? request.form);
      if (_submitted != null &&
          (_inspected != null || _submitted != request.targetKey)) {
        throw const FormatException('一次搜索仅可提交一份查询表单');
      }
      _submitted = request.targetKey;
    }
    if (hasPostLocation) {
      checkPostResult(request.uri);
      if (request.reference.isNotEmpty || helper) {
        throw const FormatException('搜索脚本获得跳转地址后只能打开一次普通结果页');
      }
    }
    final key = (probe, request.targetKey);
    final existing = _loaded[key];
    final document = existing ?? await fetch(site);
    if (hasPostLocation) {
      checkPostResult(document.uri);
      if (document.uri != request.uri || document.statusCode != 200) {
        throw const FormatException('搜索脚本结果页不能再次跳转');
      }
    }
    if (existing != null) return existing;
    if (separate) {
      if (source.declaredLegadoSearch != null && document.uri != request.uri) {
        throw const FormatException('独立搜索站点不能跳转');
      }
      authorize!(site);
    }
    _loaded[key] = document;
    // A script may return the final URL from java.connect. Only reuse a
    // plain GET in this search and never alias a probe, POST or custom request.
    if (helper &&
        !separate &&
        probe == null &&
        request.reference.isEmpty &&
        document.uri != request.uri &&
        document.uri.origin == request.uri.origin) {
      _loaded.putIfAbsent((null, document.uri.toString()), () => document);
    }
    return document;
  }

  static final _sensitive = RegExp(
    r'passw|passwd|pwd|cookie|session|credential|authorization|secret|token|login|api[_-]?key',
    caseSensitive: false,
  );
  void _checkFields(Object? data) {
    if (data is Map) {
      for (final entry in data.entries) {
        if (_sensitive.hasMatch(entry.key.toString())) {
          throw const FormatException('搜索表单不能包含登录或凭据字段');
        }
        _checkFields(entry.value);
      }
    } else if (data is List) {
      for (final item in data) {
        _checkFields(item);
      }
    }
  }
}

String? _visible(BookSource source, Uri? uri, bool Function(Uri) approved) {
  if (uri == null ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      !uri.isScheme("https") ||
      uri.origin != source.endpoint.origin ||
      !approved(uri)) {
    return null;
  }
  for (final field in uri.query.split('&')) {
    try {
      if (LegadoSearchSession._sensitive.hasMatch(
        Uri.decodeQueryComponent(field.split('=').first),
      )) {
        return null;
      }
    } on ArgumentError {
      return null;
    } on FormatException {
      return null;
    }
  }
  return uri.toString();
}

bool legadoPublicPage(
  BookSource source,
  Uri uri,
  bool Function(Uri) approved,
) => _visible(source, uri, approved) != null;

Uri? legadoResponseLocation(
  BookSource source,
  Document document,
  bool Function(Uri) approved,
) {
  final raw = document.location;
  if (raw == null ||
      raw.trim().isEmpty ||
      raw.length > 4096 ||
      raw.contains('#')) {
    return null;
  }
  try {
    final resolved = document.uri.resolve(raw);
    if (!resolved.isScheme('https') ||
        !resolved.hasAuthority ||
        resolved.userInfo.isNotEmpty ||
        resolved.origin != source.endpoint.origin) {
      return null;
    }
    final target = source.requestTarget(resolved);
    return _visible(source, target, approved) == null ? null : target;
  } on FormatException {
    return null;
  }
}

// Keep client headers, cookies and unreviewed redirect locations outside JS.
String legadoResponseMetadata(
  BookSource source,
  Document document,
  bool Function(Uri) approved, {
  bool originalLocation = false,
}) {
  final target = legadoResponseLocation(source, document, approved);
  final raw = document.location?.trim();
  if (originalLocation &&
      document.statusCode != 200 &&
      (target == null ||
          raw == null ||
          RegExp(r'[\x00-\x1f{}<>\\]|,\s*\[').hasMatch(raw))) {
    throw const FormatException('搜索表单返回的跳转地址不可用');
  }
  return jsonEncode({
    'url': _visible(source, document.uri, approved) ?? '',
    'status': document.statusCode,
    'headers': {
      'content-type': ?document.contentType,
      if (document.contentLength case final size?) 'content-length': '$size',
      if (target != null)
        'location': originalLocation ? raw : target.toString(),
    },
  });
}

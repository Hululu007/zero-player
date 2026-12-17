import '../../../../core/network/document_client.dart';
import '../../domain/book.dart';
import 'legado_request.dart';

/// Lives for one keyword and page. Nothing is shared with other searches,
/// saved books, discovery, content requests or the browser.
final class LegadoSearchSession {
  LegadoSearchSession(this.source, this.authorize);

  final BookSource source;
  final void Function(BookSource)? authorize;
  final _loaded = <String, Document>{};
  // Templated search paths are valid only for the exact request rendered
  // from this source in this search. They do not create a host-wide grant.
  final _rendered = <LegadoRequest, BookSource>{};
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
    });
  }

  LegadoRequest parse(
    String rule,
    String query,
    int page, {
    String Function(String)? evaluate,
  }) {
    final base = source.endpoint;
    final target = base.resolve(legadoAddressPart(rule));
    final site = _site(target);
    final request = LegadoRequest.parse(
      site,
      base,
      rule,
      key: query,
      page: page,
      evaluate: evaluate,
    );
    final fixed = source.declaredLegadoSearch;
    if (!identical(site, source) && fixed != null) {
      final template = fixed.pathSegments;
      final segments = request.uri.pathSegments;
      if (template.length != segments.length ||
          request.uri.origin != fixed.origin) {
        throw const FormatException('搜索地址不符合已确认的模板');
      }
      for (var i = 0; i < template.length; i++) {
        final expected = template[i].replaceAllMapped(
          RegExp(r'\{\{(key|page)\}\}'),
          (m) => m[1] == 'key' ? query : '$page',
        );
        if (segments[i] != expected ||
            expected.contains('/') ||
            expected.contains(r'\') ||
            expected == '.' ||
            expected == '..') {
          throw const FormatException('搜索路径不符合已确认的模板');
        }
      }
      _rendered[request] = site;
    } else {
      _site(request.uri);
    }
    return request;
  }

  Future<Document> load(
    LegadoRequest request,
    Future<Document> Function(BookSource site) fetch, {
    required bool helper,
  }) async {
    final site = _rendered[request] ?? _site(request.uri);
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
      if (_submitted != null && _submitted != request.targetKey) {
        throw const FormatException('一次搜索仅可提交一份查询表单');
      }
      _submitted = request.targetKey;
    }
    final existing = _loaded[request.targetKey];
    if (existing != null) return existing;
    final document = await fetch(site);
    if (separate) {
      if (source.declaredLegadoSearch != null && document.uri != request.uri) {
        throw const FormatException('独立搜索站点不能跳转');
      }
      authorize!(site);
    }
    _loaded[request.targetKey] = document;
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

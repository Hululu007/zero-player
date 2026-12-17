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
  String? _submitted;
  BookSource? _alternate;

  BookSource _site(Uri target) {
    if (target.host == source.endpoint.host) return source;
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

  LegadoRequest parse(String rule, String query, int page) {
    final base = source.endpoint;
    final target = base.resolve(legadoAddressPart(rule));
    final site = _site(target);
    return LegadoRequest.parse(site, base, rule, key: query, page: page);
  }

  Future<Document> load(
    LegadoRequest request,
    Future<Document> Function(BookSource site) fetch, {
    required bool helper,
  }) async {
    final site = _site(request.uri);
    site.requestTarget(request.uri);
    final post = request.form != null || request.json != null;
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

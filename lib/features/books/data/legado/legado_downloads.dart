part of 'legado_client.dart';

extension LegadoDownloads on LegadoBookClient {
  Future<List<Uri>> downloadLinks(
    BookSource source,
    Book book,
    Document detail,
    CancellationToken token, {
    BookRequestGuard? requestGuard,
    Map<Uri, String>? fileTypes,
  }) async {
    void check(Uri uri, String? request) {
      token.check();
      if (!source.hasLegadoDownloads ||
          uri.origin != book.uri.origin ||
          allowPage?.call(source, uri) != true) {
        throw const FormatException('请在书源管理中确认下载规则');
      }
      requestGuard?.call(uri, request);
    }

    check(detail.uri, null);
    var result = await _run(
      LegadoJob(
        source,
        detail.uri,
        LegadoOperation.downloads,
        input: detail.legadoText,
        book: book,
      ),
      token,
      requestGuard: check,
    );
    check(detail.uri, null);
    var base = detail.uri;
    Uri? resolve(String raw) {
      // An index or file address is not a URL program, form or credential.
      if (raw.isEmpty ||
          raw.length > 2048 ||
          raw.startsWith('#') ||
          RegExp(r'[\x00-\x1f{}\\]|,\s*\[').hasMatch(raw)) {
        return null;
      }
      try {
        final uri = source.resolve(base, raw);
        if (uri == detail.uri ||
            uri == book.uri ||
            uri == base ||
            uri.origin != book.uri.origin ||
            uri.path.isEmpty ||
            uri.path == '/' ||
            _unsafe.hasMatch(Uri.decodeComponent(uri.path)) ||
            uri.queryParameters.keys.any(_unsafe.hasMatch)) {
          return null;
        }
        return uri;
      } on FormatException {
        return null;
      }
    }

    if (source.legado!.fileIndex && result.separateToc) {
      final index = resolve(result.links.single);
      if (index == null) throw const FormatException('下载列表必须是本站公开地址');
      final request = LegadoRequest.parse(source, base, index.toString());
      if (request.uri != index || request.reference.isNotEmpty) {
        throw const FormatException('下载列表不能使用额外请求参数');
      }
      check(index, null);
      final page = await _fetch(
        source,
        request,
        token,
        allowRedirects: false,
        book: book,
        requestGuard: check,
      );
      if (page.uri != index) throw const FormatException('下载列表地址已变化');
      check(index, null);
      base = index;
      result = await _run(
        LegadoJob(
          source,
          index,
          LegadoOperation.downloads,
          input: page.legadoText,
          book: book,
          page: 2,
          variables: result.variables,
        ),
        token,
        requestGuard: check,
      );
      check(index, null);
    }
    final links = <Uri>{};
    for (final value in result.links) {
      final suffix = _fileType.firstMatch(value);
      final raw = suffix == null
          ? value
          : value.substring(0, suffix.start).trimRight();
      final uri = resolve(raw);
      if (uri == null) continue;
      check(uri, null);
      if (links.add(uri) && suffix != null) {
        fileTypes?[uri] = suffix[1]!.toLowerCase();
      }
      if (links.length == 4) break;
    }
    return links.toList(growable: false);
  }

  // A type hint may identify an extensionless file. It cannot add a
  // method, headers or any other options to the public GET.
  static final _fileType = RegExp(
    r""",\s*\{\s*["']?type["']?\s*:\s*["'](txt|epub)["']\s*\}$""",
    caseSensitive: false,
  );
  static final _unsafe = RegExp(
    r'(?:^|[/_.-])(?:addbookcase|logout|login|delete|remove|passwd|password|cookie|token|secret|session|authorization|api[_-]?key)(?:$|[/_.-])',
    caseSensitive: false,
  );
}

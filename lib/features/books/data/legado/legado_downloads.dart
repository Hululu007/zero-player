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
    final result = await _run(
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
    final links = <Uri>{};
    for (final value in result.links) {
      final suffix = _fileType.firstMatch(value);
      final raw = suffix == null
          ? value
          : value.substring(0, suffix.start).trimRight();
      if (raw.isEmpty) continue;
      // The result is a file address, never an instruction to execute
      // another script, submit a form or add credentials.
      if (raw.length > 2048 ||
          raw.startsWith('#') ||
          RegExp(r'[\x00-\x1f{}\\]|,\s*\[').hasMatch(raw)) {
        continue;
      }
      Uri uri;
      try {
        uri = source.resolve(detail.uri, raw);
        if (_unsafe.hasMatch(Uri.decodeComponent(uri.path)) ||
            uri.queryParameters.keys.any(_unsafe.hasMatch)) {
          continue;
        }
      } on FormatException {
        continue;
      }
      if (uri == detail.uri ||
          uri == book.uri ||
          uri.origin != book.uri.origin ||
          uri.path.isEmpty ||
          uri.path == '/') {
        continue;
      }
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

part of 'legado_client.dart';

// A downloaded file has no remote per-chapter URLs. Preserve its actual URL
// and add a local content/version marker that is never sent to the server.
final class _FileCatalog {
  _FileCatalog(this.revision, this.uri, this.chapters, this.bodies);
  final String revision;
  final Uri uri;
  final List<BookChapter> chapters;
  final Map<String, String> bodies;
}

extension _LegadoWebFile on LegadoBookClient {
  // The snapshot belongs to the live book, not a persistent script cache.
  // Never put file bytes or chapter bodies in shelf/catalogue metadata.
  static final _clients = Expando<Expando<_FileCatalog>>();
  Expando<_FileCatalog> get _opened =>
      _clients[network] ??= Expando<_FileCatalog>();

  void _checkFile(
    BookSource source,
    Book book,
    Uri uri,
    CancellationToken token,
    BookRequestGuard? guard, [
    String? reference,
  ]) {
    token.check();
    if (book.sourceId != source.id ||
        uri.origin != book.uri.origin ||
        !source.hasLegadoDownloads ||
        allowPage?.call(source, uri) != true) {
      throw const FormatException('请在书源管理中确认电子书文件来源');
    }
    guard?.call(uri, reference);
  }

  Future<_FileCatalog> _openFile(
    BookSource source,
    Book book,
    CancellationToken token,
    BookRequestGuard? guard,
  ) async {
    void check(Uri address, String? reference) {
      _checkFile(source, book, address, token, guard, reference);
    }

    check(book.uri, book.request);
    _opened[book] = null;
    final detail = await _fetch(
      source,
      _stored(source, book.uri, book.request),
      token,
      requestGuard: check,
    );
    final types = <Uri, String>{};
    final files = await downloadLinks(
      source,
      book,
      detail,
      token,
      requestGuard: guard,
      fileTypes: types,
    );
    if (files.isEmpty) throw const FormatException('详情页没有可用的本站电子书下载地址');
    final revision = bookDownloadSourceFingerprint(source);
    FormatException? failure;
    for (final uri in files) {
      check(uri, null);
      final request = LegadoRequest.parse(source, detail.uri, uri.toString());
      if (request.reference.isNotEmpty || request.uri != uri) continue;
      Document file;
      try {
        file = await withoutDocumentRetries(
          () => _fetch(
            source,
            request,
            token,
            requestGuard: check,
            allowRedirects: false,
            maxBytes: 16 * 1024 * 1024,
          ),
        );
      } on RemoteFailure catch (error) {
        if (error.retryAfter != null ||
            !const {404, 410}.contains(error.status)) {
          rethrow;
        }
        continue;
      }
      check(file.uri, null);
      if (file.uri != uri) throw const FormatException('电子书下载地址发生变化');
      _FileCatalog catalog;
      try {
        catalog = await _parseWebFile(file, revision, types[uri]);
      } on FormatException catch (error) {
        failure = error;
        continue;
      }
      check(uri, null);
      _opened[book] = catalog;
      return catalog;
    }
    throw failure ?? const FormatException('书源没有返回可用的 TXT 或 EPUB 文件');
  }

  Future<String> _fileText(
    BookSource source,
    Book book,
    BookChapter chapter,
    CancellationToken token,
    BookRequestGuard? guard,
  ) async {
    final uri = chapter.uri.removeFragment();
    _checkFile(source, book, uri, token, guard);
    final marker = RegExp(
      r'^file-(\d{1,6})-[a-f0-9]{64}$',
    ).firstMatch(chapter.uri.fragment);
    if (chapter.request.isNotEmpty || marker == null) {
      throw const FormatException('文件章节标识无效，请刷新目录');
    }
    var file = _opened[book];
    if (file == null ||
        file.revision != bookDownloadSourceFingerprint(source)) {
      // A restored chapter cannot authorize an arbitrary file request.
      // Re-evaluate the current book's rule and match the complete identity.
      file = await _openFile(source, book, token, guard);
    }
    _checkFile(source, book, file.uri, token, guard);
    final body = file.bodies[chapter.id];
    final position = int.parse(marker[1]!);
    if (file.uri != uri ||
        body == null ||
        position >= file.chapters.length ||
        file.chapters[position].title != chapter.ruleTitle) {
      throw const FormatException('电子书文件已更新，请刷新目录后重试');
    }
    return body;
  }
}

Future<_FileCatalog> _parseWebFile(
  Document document,
  String revision,
  String? hint,
) async {
  final uri = document.uri;
  final type = document.contentType?.split(';').first.trim().toLowerCase();
  final path = uri.path.toLowerCase();
  final bytes = document.bytes;
  final epub =
      type == 'application/epub+zip' ||
      ((hint == 'epub' || path.endsWith('.epub')) &&
          const {'application/zip', 'application/octet-stream'}.contains(type));
  if (bytes.isEmpty ||
      (!epub &&
          type != 'text/plain' &&
          !((hint == 'txt' || path.endsWith('.txt')) &&
              type == 'application/octet-stream'))) {
    throw const FormatException('电子书下载地址没有返回 TXT 或 EPUB');
  }
  LocalBook parsed;
  try {
    parsed = epub
        ? await parseEpubBookOffThread('book.epub', bytes)
        : RegExp(
            r'''charset\s*=\s*["']?\s*(?:big[-_]?5|cp950)\b''',
            caseSensitive: false,
          ).hasMatch(document.contentType ?? '')
        ? await Isolate.run(
            () => parseTextBookContents('book', document.legadoText),
          )
        : await parseTextBookOffThread('book.txt', bytes);
  } on Object {
    throw const FormatException('电子书文件损坏或格式不支持');
  }
  return Isolate.run(() => _indexFile(document, parsed, revision, epub));
}

_FileCatalog _indexFile(
  Document file,
  LocalBook parsed,
  String revision,
  bool epub,
) {
  final sections = parsed.sections;
  if (sections.isEmpty || sections.length > bookTransferCatalogLimit) {
    throw const FormatException('电子书章节为空或过多');
  }
  final chapters = <BookChapter>[];
  final bodies = <String, String>{};
  final hash = sha256.convert(file.bytes).toString();
  final markup = RegExp(
    r'<(?:!doctype|html|body|form|script|iframe)\b',
    caseSensitive: false,
  );
  var total = 0;
  for (final (i, section) in sections.indexed) {
    final body = section.text.trim();
    total += body.length;
    if (body.isEmpty ||
        body.length > BookChapterPages.maxLength ||
        total > 16 * 1024 * 1024 ||
        body.contains('\uFFFD') ||
        body.contains('\x00') ||
        !epub && markup.hasMatch(body)) {
      throw const FormatException('文件正文无效或过长');
    }
    final uri = file.uri.replace(fragment: 'file-$i-$hash');
    final label = bookLabel(section.title);
    final chapter = BookChapter(
      label.isEmpty ? '第 ${i + 1} 节' : label,
      uri,
      index: i,
    );
    chapters.add(chapter);
    bodies[chapter.id] = body;
  }
  return _FileCatalog(revision, file.uri, List.unmodifiable(chapters), bodies);
}

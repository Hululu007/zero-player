part of 'books_repository.dart';

/// One verified TXT file. Chapter IDs preserve catalog order and the
/// original download URL is recorded even for chapters with repeated titles.
final class DirectBookText {
  DirectBookText._(
    this._repository,
    this._book,
    this._uri,
    this._lease,
    this._bodies,
  );
  final BooksRepository _repository;
  final Book _book;
  final Uri _uri;
  final BookDownloadLease _lease;
  final Map<String, String> _bodies;

  Iterable<List<BookChapter>> batches(List<BookChapter> chapters) sync* {
    var batch = <BookChapter>[];
    var length = 0;
    for (final chapter in chapters) {
      final size = _bodies[chapter.id]!.length;
      if (batch.length == BookStoreTextBatch.chapterLimit ||
          batch.isNotEmpty && length + size > 256 * 1024) {
        yield batch;
        batch = [];
        length = 0;
      }
      batch.add(chapter);
      length += size;
    }
    if (batch.isNotEmpty) yield batch;
  }

  Future<void> saveBatch(
    List<BookChapter> chapters,
    CancellationToken token,
  ) async {
    final books = _repository;
    void check() {
      token.check();
      if (_lease != books.downloadGuard.lease() ||
          books.store.vault.isPrivate(_book.id)) {
        throw const ContentBlocked();
      }
      for (final chapter in chapters) {
        books.requireBook(_book, chapter);
        books.chapterPolicy.prepare(_book, chapter, _bodies[chapter.id]!);
      }
    }

    check();
    // A file has one origin and source revision. Preserve the individual
    // chapter identity in every proof, including repeated titles.
    final source = await books.downloadGuard.capture(
      _book,
      chapters.first,
      _book,
      BookChapter(chapters.first.title, _uri),
    );
    token.check();
    final rows = [
      for (final chapter in chapters)
        (
          body: _bodies[chapter.id]!,
          evidence: BookDownloadEvidence(
            target: _book,
            targetChapter: chapter,
            targetFingerprint: source.targetFingerprint,
            targetEpoch: source.targetEpoch,
            origin: _book,
            originChapter: BookChapter(chapter.title, _uri),
            originFingerprint: source.originFingerprint,
            originEpoch: source.originEpoch,
          ),
        ),
    ];
    await books.store.savePublicTextBatch(
      _book,
      rows,
      check: () {
        check();
        books.requireDownloadEvidence(source);
      },
      // All proofs above use the same book, file, fingerprints and epochs.
      // Validate that source in the transaction. check() covers each title,
      // target URI and body again immediately before commit.
      validate: () => books.downloadGuard.validate(source, expected: _lease),
    );
  }
}

typedef DirectBookPart = ({
  List<BookChapter> pending,
  String progress,
  Future<DirectBookText?> Function(void Function(int) onBytes) load,
});

extension BookDirectDownload on BooksRepository {
  bool hasDirectText(Book book) =>
      book.kind == BookKind.text &&
      !store.vault.isPrivate(book.id) &&
      _directText[book.id]?.lease == downloadGuard.lease();

  bool hasVolumeText(Book book) =>
      hasDirectText(book) &&
      _directText[book.id]!.links.length == 1 &&
      _directText[book.id]!.links.single == bookVolumeIndex(book);

  // Cached shelf catalogs have no in-memory links yet. The full download
  // always refreshes the catalog and requires its advertised link first.
  bool canOfferDirectText(Book book) {
    if (book.kind != BookKind.text || store.vault.isPrivate(book.id)) {
      return false;
    }
    if (hasDirectText(book) || bookVolumeIndex(book) != null) return true;
    final source = _sourceAccess.entry(book.sourceId)?.source;
    return source != null &&
        source.hasLegadoDownloads &&
        source.legado!.webFile == false &&
        _allowLegadoPage(source, book.uri);
  }

  Future<List<DirectBookPart>?> directTextParts(
    Book book,
    List<BookChapter> catalog,
    List<BookChapter> pending,
    CancellationToken token,
  ) async {
    final link = _directText[book.id];
    if (link == null || !hasDirectText(book) || catalog.length < 2) return null;
    final source = await _active(book);
    await chapterPolicy.load();
    if (source.format != BookFormat.html ||
        link.fingerprint != bookDownloadSourceFingerprint(source) ||
        catalog.any(
          (c) =>
              c.uri.scheme != 'https' ||
              c.uri.origin != book.uri.origin ||
              !_chapterTargetAllowed(book, c) ||
              !policy.textAllowed(c.title),
        )) {
      return null;
    }
    final segmented =
        link.links.singleOrNull == bookVolumeIndex(book) &&
        link.links.length == 1;
    void check() {
      token.check();
      if (source.hasLegadoDownloads && !_allowLegadoPage(source, book.uri) ||
          link.lease != downloadGuard.lease() ||
          store.vault.isPrivate(book.id)) {
        throw const ContentBlocked();
      }
    }

    Future<Document> fetch(
      Uri uri, {
      bool index = false,
      void Function(int)? onBytes,
    }) async {
      check();
      final data = await _withBookRequestGuard(
        source,
        book,
        token,
        (active, guard) => withoutDocumentRetries(
          () => withRequestPriority(
            RequestPriority.background,
            () => client.fetch(
              source,
              uri,
              active,
              requestGuard: guard,
              allowRedirects: false,
              onBytes: onBytes,
              maxBytes: index ? 512 * 1024 : 16 * 1024 * 1024,
              txtVolume: segmented && !index,
            ),
          ),
        ),
        invalidationIsBlocked: true,
      );
      check();
      if (data.uri != uri) throw const FormatException('下载地址已变化');
      return data;
    }

    final List<BookTextVolume> volumes;
    if (segmented) {
      final page = await fetch(link.links.single, index: true);
      final parts = await compute(parseBookTextVolumes, (
        page,
        book,
        catalog.length,
      ));
      check();
      if (parts == null) return null;
      volumes = parts;
    } else {
      volumes = [(start: 0, end: catalog.length, uri: link.links.first)];
    }
    final needed = {for (final c in pending) c.id};
    final result = <DirectBookPart>[];
    for (final (index, volume) in volumes.indexed) {
      final rows = catalog.sublist(volume.start, volume.end);
      final selected = rows.where((c) => needed.remove(c.id)).toList();
      if (selected.isEmpty) continue;
      result.add((
        pending: selected,
        progress: segmented
            ? '正在下载并核对 TXT 第 ${index + 1}/${volumes.length} 卷'
            : '正在下载整本 TXT 并核对目录',
        load: (onBytes) async {
          var offset = 0;
          // Mirrors describe the same book. Only advance on a missing
          // file, malformed response or catalogue mismatch, never on a
          // cancellation, permission change, throttle or server refusal.
          for (final uri in segmented ? [volume.uri] : link.links) {
            check();
            var received = 0;
            Document data;
            try {
              data = await fetch(
                uri,
                onBytes: (count) {
                  received = count;
                  onBytes(offset + count);
                },
              );
            } on RemoteFailure catch (error) {
              if (segmented ||
                  error.retryAfter != null ||
                  !const {404, 410}.contains(error.status)) {
                rethrow;
              }
              offset += received;
              continue;
            }
            offset += received;
            final type = data.contentType
                ?.split(';')
                .first
                .trim()
                .toLowerCase();
            if (type != 'text/plain' &&
                !((segmented || uri.path.toLowerCase().endsWith('.txt')) &&
                    type == 'application/octet-stream')) {
              continue;
            }
            final bodies = segmented
                ? await compute(splitBookTextVolume, (data, book, volume, rows))
                : await compute(_splitDirectText, (
                    data,
                    rows,
                    source.hasLegadoDownloads,
                  ));
            check();
            if (bodies != null) {
              return DirectBookText._(this, book, uri, link.lease, bodies);
            }
          }
          return null;
        },
      ));
    }
    return needed.isEmpty ? result : null;
  }
}

Map<String, String>? _splitDirectText(
  (Document, List<BookChapter>, bool) input,
) {
  final (document, catalog, legado) = input;
  final text = legado ? document.legadoText : document.text;
  if (text.contains('\x00') ||
      text.contains('\uFFFD') ||
      RegExp(
        r'<(?:!doctype|html|script|iframe)\b',
        caseSensitive: false,
      ).hasMatch(text)) {
    return null;
  }
  final titles = {for (final c in catalog) c.title.trim()};
  if (titles.length != catalog.length || titles.contains('')) return null;
  final bodies = <String, String>{};
  var index = -1;
  var buffer = StringBuffer();
  bool finish() {
    if (index < 0) return true;
    final body = buffer.toString().trim();
    if (body.isEmpty || body.length > 500000) return false;
    bodies[catalog[index].id] = body;
    buffer = StringBuffer();
    return true;
  }

  final heading = RegExp(r'^第[零〇一二三四五六七八九十百千万两0-9]{1,12}[章节回卷部]');
  for (final line in LineSplitter.split(text)) {
    final key = line.trim();
    if (titles.contains(key)) {
      if (!finish() ||
          ++index >= catalog.length ||
          catalog[index].title.trim() != key) {
        return null;
      }
    } else {
      if (heading.hasMatch(key) && key.length <= 100) return null;
      if (index >= 0) {
        buffer.writeln(line);
        if (buffer.length > 500002) return null;
      }
    }
  }
  if (index != catalog.length - 1 ||
      !finish() ||
      bodies.length != catalog.length) {
    return null;
  }
  return bodies;
}

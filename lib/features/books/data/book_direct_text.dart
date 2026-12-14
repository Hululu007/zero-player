part of 'books_repository.dart';

/// The archive stays in memory. Only exact, ordered and unique catalogue
/// matches can be committed, with the URL that actually supplied the text.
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

  Future<void> save(BookChapter chapter, CancellationToken token) async {
    final books = _repository;
    final body = _bodies[chapter.id]!;
    void check() {
      token.check();
      if (_lease != books.downloadGuard.lease() ||
          books.store.vault.isPrivate(_book.id) ||
          !books._chapterTargetAllowed(_book, chapter)) {
        throw const ContentBlocked();
      }
      books.requireBook(_book, chapter);
    }

    check();
    final evidence = await books.downloadGuard.capture(
      _book,
      chapter,
      _book,
      BookChapter(chapter.title, _uri),
    );
    check();
    books.chapterPolicy.prepare(_book, chapter, body);
    await books.store.saveProvenText(_book, chapter, body, evidence, () async {
      check();
      await books.downloadGuard.validate(evidence, expected: _lease);
      check();
      books.chapterPolicy.prepare(_book, chapter, body);
    });
  }
}

extension BookDirectDownload on BooksRepository {
  bool hasDirectText(Book book) =>
      book.kind == BookKind.text &&
      !store.vault.isPrivate(book.id) &&
      _directText[book.id]?.lease == downloadGuard.lease();

  Future<DirectBookText?> directText(
    Book book,
    List<BookChapter> catalog,
    CancellationToken token,
  ) async {
    final link = _directText[book.id];
    if (link == null || !hasDirectText(book) || catalog.length < 2) return null;
    final source = await _active(book);
    if (source.format != BookFormat.html ||
        link.fingerprint != bookDownloadSourceFingerprint(source) ||
        catalog.any(
          (c) =>
              c.uri.host != book.uri.host ||
              !_chapterTargetAllowed(book, c) ||
              !policy.textAllowed(c.title),
        )) {
      return null;
    }
    return _withBookRequestGuard(source, book, token, (active, guard) async {
      final data = await withoutDocumentRetries(
        () => withRequestPriority(
          RequestPriority.background,
          () => client.fetch(
            source,
            link.uri,
            active,
            requestGuard: guard,
            allowRedirects: false,
            maxBytes: 16 * 1024 * 1024,
          ),
        ),
      );
      active.check();
      if (data.contentType?.split(';').first.trim().toLowerCase() !=
              'text/plain' ||
          data.uri != link.uri) {
        return null;
      }
      final bodies = await compute(_splitDirectText, (data, catalog));
      active.check();
      if (link.lease != downloadGuard.lease()) throw const ContentBlocked();
      return bodies == null
          ? null
          : DirectBookText._(this, book, link.uri, link.lease, bodies);
    }, invalidationIsBlocked: true);
  }
}

Map<String, String>? _splitDirectText((Document, List<BookChapter>) input) {
  final (document, catalog) = input;
  final text = document.text;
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

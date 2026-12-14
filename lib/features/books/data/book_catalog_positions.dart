part of 'book_catalog_rebuild.dart';

typedef ChapterPresentation = ({String text, int bodyStart, int sourceStart});
ChapterPresentation chapterPresentation(String title, String body) {
  final heading = '$title\n\n';
  final newline = body.indexOf('\n');
  final first = newline == -1 ? body : body.substring(0, newline);
  if (first.trim() != title.trim()) {
    return (text: '$heading$body', bodyStart: heading.length, sourceStart: 0);
  }
  if (newline == -1) {
    return (text: title, bodyStart: title.length, sourceStart: body.length);
  }
  final rest = body
      .substring(newline + 1)
      .replaceFirst(RegExp(r'^(?:[ \t]*\r?\n)+'), '');
  return (
    text: rest.isEmpty ? title : '$heading$rest',
    bodyStart: rest.isEmpty ? title.length : heading.length,
    sourceStart: body.length - rest.length,
  );
}

typedef BookLocation = ({BookChapter chapter, double fraction, int? offset});
typedef _PositionSpan = ({
  BookChapter source,
  int start,
  int end,
  int at,
  _Layout layout,
});

// Reader offsets include a displayed heading. Rebuild spans use the raw body.
// A length-changing substitution has no reliable character correspondence.
typedef _Layout = ({int length, int shift, bool exact});
_Layout _layout(
  BooksRepository books,
  Book book,
  BookChapter chapter,
  String raw, {
  String? prepared,
}) {
  final visible = books.readingCleanup.apply(
    book,
    prepared ?? books.chapterPolicy.prepare(book, chapter, raw),
  );
  final shown = chapterPresentation(chapter.title, visible);
  return (
    length: raw.length,
    shift: shown.bodyStart - shown.sourceStart,
    exact: visible == raw,
  );
}

int? _rawOffset(_Layout layout, double fraction, int? offset) {
  if (!layout.exact) return null;
  if (offset == null) return (fraction.clamp(0, 1) * layout.length).floor();
  if (offset == 0) return 0;
  final raw = offset - layout.shift;
  if (raw > layout.length) return null;
  return raw.clamp(0, layout.length);
}

BookLocation _location(BookChapter chapter, _Layout layout, int raw) => (
  chapter: chapter,
  fraction: raw / layout.length,
  offset: raw == 0
      ? 0
      : (raw + layout.shift).clamp(0, layout.length + layout.shift),
);

final class RebuiltPositions {
  RebuiltPositions._(this.chapter, this._layout, this._spans);
  final BookChapter chapter;
  final _Layout _layout;
  final List<_PositionSpan> _spans;

  BookLocation? original(double fraction, int? offset) {
    final raw = _rawOffset(_layout, fraction, offset);
    if (raw == null) return null;
    // The two newlines inserted between sources belong to neither source.
    final span = _spans.lastWhere((s) => s.at <= raw);
    if (!span.layout.exact) return null;
    final point = (span.start + raw - span.at).clamp(span.start, span.end);
    return _location(span.source, span.layout, point);
  }

  BookLocation? _rebuilt(BookLocation original) {
    for (final span in _spans) {
      if (span.source.id != original.chapter.id ||
          span.source.title != original.chapter.title) {
        continue;
      }
      final point = _rawOffset(span.layout, original.fraction, original.offset);
      if (point == null ||
          !_layout.exact ||
          point < span.start ||
          point > span.end ||
          point == span.end && span.end < span.layout.length) {
        continue;
      }
      if (span.start == 0 &&
          span.end == span.layout.length &&
          _spans.length == 1 &&
          span.layout.shift == _layout.shift) {
        return (
          chapter: chapter,
          fraction: original.fraction,
          offset: original.offset,
        );
      }
      return _location(chapter, _layout, span.at + point - span.start);
    }
    return null;
  }
}

extension BookCatalogPositions on BookCatalogRebuild {
  Future<RebuiltPositions?> positions(
    Book book,
    BookChapter chapter,
    CancellationToken token,
  ) async {
    RebuiltPositions? result;
    await books.readText(
      book,
      chapter,
      token,
      offlineOnly: true,
      onPositions: (map) => result = map,
    );
    return result;
  }

  Future<BookLocation?> counterpart(
    BookShelfEntry entry,
    List<BookChapter> rebuilt,
    CancellationToken token,
  ) async {
    final last = entry.last;
    if (last == null || rebuilt.isEmpty) return null;
    final book = entry.book;
    try {
      await books.readingCleanup.load();
      token.check();
      final old = rebuilt.where((c) => c.id == last).firstOrNull;
      if (old != null) {
        final map = await positions(book, old, token);
        return map?.original(entry.position, entry.textOffset);
      }
      final source = entry.chapters.where((c) => c.id == last).firstOrNull;
      if (source == null) return null;
      final original = (
        chapter: source,
        fraction: entry.position,
        offset: entry.textOffset,
      );
      final metadata = await books.store.readBookValue(
        book,
        rebuiltCatalogKey(book),
      );
      if (metadata case {'indexBySource': final Map index}) {
        final starts = index[last];
        if (starts is! List || starts.isEmpty || starts.length.isOdd) {
          return null;
        }
        final body = (await books.offlineText(book, source, token)).body;
        if (body == null) return null;
        final raw = _rawOffset(
          _layout(books, book, source, body),
          entry.position,
          entry.textOffset,
        );
        if (raw == null) return null;
        for (var i = starts.length - 2; i >= 0; i -= 2) {
          if (starts[i] case final int start when start <= raw) {
            final n = starts[i + 1];
            if (n is! int || n < 0 || n >= rebuilt.length) return null;
            return (await positions(
              book,
              rebuilt[n],
              token,
            ))?._rebuilt(original);
          }
        }
        return null;
      }
      // Catalogs created before the reverse index still have verified slices.
      for (final chapter in rebuilt) {
        token.check();
        final spans = await books.store.readBookValue(
          book,
          'books_rebuilt_chapter:${book.id}:${chapter.id}',
        );
        if (spans is! List ||
            !spans.any(
              (span) =>
                  span is Map &&
                  span['chapter'] is Map &&
                  BookChapter.fromJson(span['chapter'] as Map).id == last,
            )) {
          continue;
        }
        final location = (await positions(
          book,
          chapter,
          token,
        ))?._rebuilt(original);
        if (location != null) return location;
      }
    } on Exception {
      token.check();
    }
    return null;
  }
}

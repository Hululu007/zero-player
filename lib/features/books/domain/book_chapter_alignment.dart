import 'book.dart';

final _chapterPattern = RegExp(r'^第\s*([0-9]+)\s*章\s*(.*)$');

typedef _NumberedTitle = ({int number, String name});

_NumberedTitle? _numbered(String title) {
  final match = _chapterPattern.firstMatch(title.trim());
  if (match == null) return null;
  final number = int.tryParse(match[1]!);
  return number == null
      ? null
      : (number: number, name: bookIdentity(match[2]!));
}

/// Index a verified edition once for a download batch. Shifted numbering can
/// match only a unique subtitle with two nearby anchors at the same offset.
final class BookChapterFallbackIndex {
  BookChapterFallbackIndex(this._chapters) {
    for (var i = 0; i < _chapters.length; i++) {
      final title = bookIdentity(_chapters[i].title);
      _titles.update(title, (_) => null, ifAbsent: () => i);
    }
  }

  final List<BookChapter> _chapters;
  final _titles = <String, int?>{};
  late final _numbers = _indexSubtitles();

  // Most editions match by full title. Only build the second index when
  // there is a shifted chapter to align.
  ({List<_NumberedTitle?> titles, Map<String, int?> byName}) _indexSubtitles() {
    final titles = <_NumberedTitle?>[];
    final byName = <String, int?>{};
    for (var i = 0; i < _chapters.length; i++) {
      final number = _numbered(_chapters[i].title);
      titles.add(number);
      if (number != null && number.name.isNotEmpty) {
        byName.update(number.name, (_) => null, ifAbsent: () => i);
      }
    }
    return (titles: titles, byName: byName);
  }

  _NumberedTitle? _uniqueNumbered(int index) {
    final title = _numbers.titles[index];
    if (title == null || _numbers.byName[title.name] != index) return null;
    // A differently punctuated duplicate may not parse as a numbered title.
    return _titles[bookIdentity(_chapters[index].title)] == index
        ? title
        : null;
  }

  BookChapter? match(BookChapter reference, BookChapterFallbackIndex other) {
    final key = bookIdentity(reference.title);
    if (key.isEmpty) return null;
    final from = _titles[key];
    if (from == null) return null;
    final original = _chapters[from];
    if (!identical(original, reference) &&
        (original.id != reference.id || original.uri != reference.uri)) {
      return null;
    }
    if (other._titles.containsKey(key)) {
      final index = other._titles[key];
      return index == null ? null : other._chapters[index];
    }
    if (!_chapterPattern.hasMatch(original.title.trim())) return null;
    final title = _numbers.titles[from];
    if (title == null || _numbers.byName[title.name] != from) return null;
    final to = other._numbers.byName[title.name];
    if (to == null) return null;
    final candidate = other._uniqueNumbered(to);
    if (candidate == null) return null;
    final drift = candidate.number - title.number;
    var anchors = 0;
    for (final step in [-2, -1, 1, 2]) {
      if (_isAnchor(from, to, step, drift, other)) anchors++;
    }
    return anchors >= 2 ? other._chapters[to] : null;
  }

  bool _isAnchor(
    int from,
    int to,
    int step,
    int drift,
    BookChapterFallbackIndex other,
  ) {
    final a = from + step;
    final b = to + step;
    if (a < 0 ||
        b < 0 ||
        a >= _chapters.length ||
        b >= other._chapters.length) {
      return false;
    }
    final left = _uniqueNumbered(a);
    final right = other._uniqueNumbered(b);
    return left != null &&
        right != null &&
        left.name == right.name &&
        left.number - _numbers.titles[from]!.number == step &&
        right.number - left.number == drift;
  }
}

/// A number-only title needs two preceding, fully named chapters to agree.
/// Conflicting subtitles, split chapters and repeated boundaries stay ambiguous.
int? bookChapterTailBoundary(
  List<BookChapter> current,
  List<BookChapter> other,
) {
  if (current.isEmpty || other.isEmpty) return null;
  final key = bookIdentity(current.last.title);
  if (key.isEmpty) return null;
  int? exact;
  for (var i = 0; i < other.length; i++) {
    if (bookIdentity(other[i].title) != key) continue;
    if (exact != null) return null;
    exact = i;
  }
  if (exact != null) {
    if (current.length == 1) return exact;
    if (exact == 0) return null;
    final previous = bookIdentity(current[current.length - 2].title);
    if (previous.isEmpty || previous != bookIdentity(other[exact - 1].title)) {
      return null;
    }
    for (var i = 0; i < current.length - 1; i++) {
      if (bookIdentity(current[i].title) == key) return null;
    }
    return exact;
  }
  final last = _numbered(current.last.title);
  if (last == null || current.length < 3) return null;
  int? boundary;
  for (var i = 0; i < other.length; i++) {
    final candidate = _numbered(other[i].title);
    if (candidate == null || candidate.number != last.number) continue;
    if (boundary != null || last.name.isNotEmpty && candidate.name.isNotEmpty) {
      return null;
    }
    boundary = i;
  }
  if (boundary == null || boundary < 2) return null;
  for (var offset = 1; offset <= 2; offset++) {
    final a = _numbered(current[current.length - 1 - offset].title);
    final b = _numbered(other[boundary - offset].title);
    if (a == null ||
        b == null ||
        a.number != last.number - offset ||
        b.number != a.number ||
        a.name.isEmpty ||
        a.name != b.name) {
      return null;
    }
  }
  // The two preceding anchors have already been checked.
  for (var i = 0; i < current.length - 3; i++) {
    if (_numbered(current[i].title)?.number == last.number) return null;
  }
  return boundary;
}

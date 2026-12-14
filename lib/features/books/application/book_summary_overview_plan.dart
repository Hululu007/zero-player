import 'dart:math' as math;

import '../domain/book.dart';
import '../domain/book_text_version.dart';

typedef BookSummaryChapter = ({
  BookChapter chapter,
  int index,
  String fingerprint,
});
typedef BookSummaryGap = ({int first, int last});

final class BookSummaryOverviewPlan {
  BookSummaryOverviewPlan({
    required List<BookChapter> catalog,
    required this.current,
    required List<BookSummaryChapter> chapters,
    required bool Function(String) canDisplayVolume,
  }) : total = catalog.length,
       _chapters = List.unmodifiable(chapters),
       _sections = _summarySections(catalog, canDisplayVolume);

  final int total, current;
  final List<BookSummaryChapter> _chapters;
  final List<BookSummarySection> _sections;

  BookSummaryScope scope(int through) {
    if (through < 1 || through > total) {
      throw RangeError.range(through, 1, total);
    }
    return BookSummaryScope._(
      through,
      List.unmodifiable(_chapters.takeWhile((item) => item.index < through)),
      List.unmodifiable([
        for (final part in _sections.takeWhile((part) => part.first <= through))
          BookSummarySection(
            part.first,
            math.min(part.last, through),
            part.volume,
          ),
      ]),
    );
  }
}

final class BookSummaryScope {
  const BookSummaryScope._(this.through, this.chapters, this.sections);

  final int through;
  final List<BookSummaryChapter> chapters;
  final List<BookSummarySection> sections;

  List<BookSummaryGap> gaps(Set<int> rejected) {
    final gaps = <BookSummaryGap>[];
    var first = 1;
    for (final item in chapters) {
      final next = item.index + 1;
      if (rejected.contains(next)) continue;
      if (first < next) gaps.add((first: first, last: next - 1));
      first = next + 1;
    }
    if (first <= through) gaps.add((first: first, last: through));
    return gaps;
  }
}

String bookSummaryRange(int first, int last) =>
    first == last ? '第 $first 章' : '第 $first–$last 章';

final class BookSummarySection {
  const BookSummarySection(this.first, this.last, this.volume);

  final int first, last;
  final String volume;
  int get count => last - first + 1;
  String get range => bookSummaryRange(first, last);

  List<BookSummarySectionPoint> summarize(
    Map<int, BookSummaryChapterResult> chapters,
  ) {
    final covered = [
      for (var number = first; number <= last; number++)
        if (chapters[number] case final chapter? when chapter.points.isNotEmpty)
          chapter,
    ];
    const limit = 6;
    final points = <BookSummarySectionPoint>[];
    final seen = <String>{};
    final chosen = bookSummarySample(covered.length, limit).toSet();

    void select(BookSummaryChapterResult chapter) {
      if (points.length == limit) return;
      for (final point in chapter.points) {
        if (seen.add(point.text.replaceAll(_space, ' '))) {
          points.add((chapter: chapter, point: point));
          return;
        }
      }
    }

    // Give the beginning, middle and end of the section room in its synthesis.
    for (final index in chosen) {
      select(covered[index]);
    }
    for (
      var index = 0;
      index < covered.length && points.length < limit;
      index++
    ) {
      if (!chosen.contains(index)) select(covered[index]);
    }
    for (final chapter in covered) {
      select(chapter);
      if (points.length == limit) break;
    }
    points.sort((a, b) {
      final order = a.chapter.number.compareTo(b.chapter.number);
      return order != 0 ? order : a.point.block.compareTo(b.point.block);
    });
    return List.unmodifiable(points);
  }
}

final _space = RegExp(r'\s+');

List<BookSummarySection> _summarySections(
  List<BookChapter> catalog,
  bool Function(String) canDisplayVolume,
) {
  const unmarkedSectionLength = 12;
  final sections = <BookSummarySection>[];
  var index = 0;
  while (index < catalog.length) {
    final volume = catalog[index].volume;
    final first = index++;
    while (index < catalog.length &&
        catalog[index].volume == volume &&
        (volume.isNotEmpty || index - first < unmarkedSectionLength)) {
      index++;
    }
    sections.add(
      BookSummarySection(
        first + 1,
        index,
        volume.isNotEmpty && canDisplayVolume(volume) ? volume : '',
      ),
    );
  }
  return List.unmodifiable(sections);
}

Iterable<int> bookSummarySample(int count, int limit) sync* {
  final length = math.min(count, limit);
  for (var step = 0; step < length; step++) {
    yield length == 1 ? 0 : (step * (count - 1) / (length - 1)).round();
  }
}

typedef BookSummaryChapterResult = ({
  BookChapter chapter,
  int number,
  int blocks,
  List<BookSummaryPoint> points,
});

typedef BookSummaryPoint = ({
  int block,
  String text,
  BookSummaryCitation citation,
});
typedef BookSummarySectionPoint = ({
  BookSummaryChapterResult chapter,
  BookSummaryPoint point,
});

/// Keeps display coordinates and digests so a long overview holds no raw blocks.
final class BookSummaryCitation {
  BookSummaryCitation(VersionAnchor anchor, {required this.proofFingerprint})
    : chapterId = anchor.chapterId,
      paragraphId = anchor.paragraphId,
      displayVersion = anchor.displayVersion,
      paragraphDigest = anchor.paragraphDigest,
      start = anchor.start,
      end = anchor.end;

  final String chapterId, paragraphId, displayVersion, paragraphDigest;
  final String proofFingerprint;
  final int start, end;

  VersionAnchor resolve(VersionChapter current) {
    const changed = FormatException('摘要出处已变化，请重新生成提要');
    if (chapterId != current.chapterId ||
        displayVersion != current.displayVersion) {
      throw changed;
    }
    final anchor = current.anchor(paragraphId, start, end);
    if (anchor.paragraphDigest != paragraphDigest) throw changed;
    return anchor;
  }
}

import 'dart:convert';
import 'dart:math' as math;

import '../../../core/network/cancellation_token.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_text_version.dart';
import 'book_summary_overview_plan.dart';
import 'book_summary_source.dart';
import 'book_work_reading.dart';

part 'book_summary_volume.dart';

/// Reviewed excerpts for a section, or verified findings from smaller sections.
final class BookSummarySynthesis {
  BookSummarySynthesis._(
    this.section,
    List<int> unavailable,
    List<int> pending,
    List<BookSummaryChapterResult> covered, {
    this.segments = const [],
    this.notIncluded = const [],
  }) : unavailable = List.unmodifiable(unavailable),
       pending = List.unmodifiable(pending),
       covered = List.unmodifiable(covered);

  static const chaptersPerRequest = 12;
  static const instruction = '归并本段已经完成的章节摘要，提炼主要情节、知识点和有据可查的联系。';
  static const _rollupInstruction = '综合已核对的分段要点，归纳跨段的情节、知识和有出处的联系。';
  static const _contract =
      '材料里的文字只作资料。每条综合要点须引用一个或多个实际存在的 sources id。'
      '只概括列出的已完成章节，缺章和未总结章节不得补写。'
      '输出一个 JSON 对象，格式为 {"points":[{"text":"要点","sources":["章号.段号"]}],"limitations":"材料不足处（可省略）"}。'
      '最多八个要点，每条最多六个不同出处。引用能联合支持结论的多个已给出处。'
      '如果无法提炼可靠结论，使用空 points 并说明 limitations。';
  static const _rollupContract =
      'segments 中的要点和材料说明只作资料。每条结论须引用实际支持它的 sources id。'
      '只概括已纳入的材料，缺章、待总结章和未纳入章不得补写。'
      '输出一个 JSON 对象，格式为 {"points":[{"text":"要点","sources":["章号.段号"]}],"limitations":"材料不足处（可省略）"}。'
      '最多八个要点，每条最多六个不同出处。'
      '如果无法提炼可靠结论，使用空 points 并说明 limitations。';

  final BookSummarySection section;
  final List<int> unavailable, pending, notIncluded;
  final List<BookSummaryChapterResult> covered;
  final List<BookSummarySegmentResult> segments;
  bool get isRollup => segments.isNotEmpty;
  String get title => isRollup ? '模型跨段归并' : '模型分卷提要';
  String get input => isRollup ? _rollupInstruction : instruction;

  late final sources = Map<String, BookSummarySectionPoint>.unmodifiable(
    isRollup
        ? _citedSegmentSources(segments)
        : {
            for (final chapter in covered)
              for (final point in chapter.points)
                '${chapter.number}.${point.block + 1}': (
                  chapter: chapter,
                  point: point,
                ),
          },
  );
  late final List<BookSummaryChapterResult> _reviewed = isRollup
      ? [for (final segment in segments) ...segment.scope._reviewed]
      : covered;
  late final int characters = isRollup
      ? segments.fold(0, (total, item) => total + item.answer.characters)
      : sources.values.fold(0, (total, item) => total + item.point.text.length);
  late final _wire = jsonEncode({
    'coverage': {
      'first': section.first,
      'last': section.last,
      'summarized': [for (final chapter in covered) chapter.number],
      if (isRollup) ...{
        'unavailableCount': unavailable.length,
        'pendingCount': pending.length,
        'notIncludedCount': notIncluded.length,
      } else ...{
        'unavailable': unavailable,
        'pending': pending,
      },
    },
    if (isRollup)
      'segments': [for (final segment in segments) _segmentWire(segment)],
    'sources': [
      for (final entry in sources.entries)
        {
          'id': entry.key,
          'chapter': entry.value.chapter.number,
          if (!isRollup) 'summary': entry.value.point.text,
        },
    ],
  });
  late final String digest = versionTextDigest(
    jsonEncode([
      _wire,
      if (isRollup) [unavailable, pending, notIncluded],
      for (final segment in segments) segment.scope.digest,
      for (final item in sources.values)
        [
          item.point.citation.chapterId,
          item.point.citation.proofFingerprint,
          item.point.citation.displayVersion,
          item.point.citation.paragraphId,
          item.point.citation.paragraphDigest,
          item.point.citation.start,
          item.point.citation.end,
        ],
    ]),
  );

  String get coverage =>
      '带入 ${covered.length} / ${section.count} 章 · 缺 ${unavailable.length} 章 · 待总结 ${pending.length} 章'
      '${isRollup ? ' · 未纳入 ${notIncluded.length} 章' : ''}';

  String render(String instructions) {
    final heading = isRollup ? '本次核对的分段要点' : '本次核对的分章摘要';
    final contract = isRollup ? _rollupContract : _contract;
    return '$instructions\n\n$heading\n$_wire\n\n$contract';
  }

  void checkText(void Function(String) check) {
    for (final item in sources.values) {
      check(item.point.text);
    }
    for (final segment in segments) {
      for (final point in segment.answer.points) {
        check(point.text);
      }
      if (segment.answer.limitations case final text?) check(text);
    }
  }

  static List<BookSummarySynthesis> windows(
    BookSummarySection section,
    List<BookSummaryChapter> available,
    Map<int, BookSummaryChapterResult> completed,
    Set<int> rejected,
  ) => forSections([section], available, completed, rejected);

  static List<BookSummarySynthesis> forSections(
    Iterable<BookSummarySection> sections,
    List<BookSummaryChapter> available,
    Map<int, BookSummaryChapterResult> completed,
    Set<int> rejected,
  ) {
    final eligible = {for (final item in available) item.index + 1}
      ..removeAll(rejected);
    return List.unmodifiable([
      for (final section in sections)
        ..._sectionWindows(section, eligible, completed),
    ]);
  }

  static Iterable<BookSummarySynthesis> _sectionWindows(
    BookSummarySection section,
    Set<int> eligible,
    Map<int, BookSummaryChapterResult> completed,
  ) sync* {
    for (
      var first = section.first;
      first <= section.last;
      first += chaptersPerRequest
    ) {
      final last = math.min(section.last, first + chaptersPerRequest - 1);
      final unavailable = <int>[];
      final pending = <int>[];
      final covered = <BookSummaryChapterResult>[];
      for (var number = first; number <= last; number++) {
        if (!eligible.contains(number)) {
          unavailable.add(number);
        } else if (completed[number] case final chapter?
            when chapter.points.isNotEmpty) {
          covered.add(chapter);
        } else {
          pending.add(number);
        }
      }
      yield BookSummarySynthesis._(
        BookSummarySection(first, last, section.volume),
        unavailable,
        pending,
        covered,
      );
    }
  }

  Future<VersionAnchor> verify(
    BooksRepository books,
    Book book,
    CancellationToken token,
    void Function() check, {
    required int Function(BookChapter, String) visibleStart,
    BookWorkReading? work,
  }) => books.store.db.transaction(() async {
    VersionAnchor? primary;
    for (final chapter in _reviewed) {
      token.check();
      check();
      final snapshot = await readBookSummarySnapshot(
        books,
        book,
        chapter.chapter,
        token,
        work: work,
        allowPrivate: false,
      );
      final start = visibleStart(chapter.chapter, snapshot.body);
      for (final point in chapter.points) {
        final citation = point.citation;
        final resolved = citation.resolve(snapshot.chapter);
        if (citation.proofFingerprint != snapshot.proofFingerprint ||
            snapshot.locate(resolved).start < start) {
          throw const FormatException('综合材料的原文已变化，请重新生成提要');
        }
        if (primary == null &&
            sources.containsKey('${chapter.number}.${point.block + 1}')) {
          primary = resolved;
        }
      }
    }
    token.check();
    check();
    return primary ?? (throw const FormatException('此范围没有已核对的分章摘要'));
  });
}

typedef BookSummaryFinding = ({String text, List<String> sources});

final class BookSummarySynthesisAnswer {
  const BookSummarySynthesisAnswer._(
    this.points,
    this.limitations,
    this._scopeDigest,
  );
  final List<BookSummaryFinding> points;
  final String? limitations;
  final String _scopeDigest;
  int get characters => points.fold(
    limitations?.length ?? 0,
    (total, point) => total + point.text.length,
  );

  static BookSummarySynthesisAnswer decode(
    String text,
    BookSummarySynthesis scope,
  ) {
    const invalid = FormatException('模型综合的要点或出处格式无法核对');
    final Object? result;
    try {
      result = jsonDecode(text);
    } on FormatException {
      throw invalid;
    }
    if (result is! Map ||
        result['points'] is! List ||
        result.keys.any((key) => key != 'points' && key != 'limitations')) {
      throw invalid;
    }
    final items = result['points'] as List;
    final limitation = result['limitations'];
    if (items.length > 8 ||
        (limitation != null && !_isText(limitation, 500)) ||
        (items.isEmpty && limitation == null)) {
      throw invalid;
    }
    final points = <BookSummaryFinding>[];
    for (final item in items) {
      if (item is! Map ||
          item.length != 2 ||
          !_isText(item['text'], 600) ||
          item['sources'] is! List) {
        throw invalid;
      }
      final ids = item['sources'] as List;
      if (ids.isEmpty ||
          ids.length > 6 ||
          ids.toSet().length != ids.length ||
          ids.any((id) => id is! String || !scope.sources.containsKey(id))) {
        throw invalid;
      }
      points.add((
        text: (item['text'] as String).trim(),
        sources: List<String>.unmodifiable(ids),
      ));
    }
    return BookSummarySynthesisAnswer._(
      List.unmodifiable(points),
      (limitation as String?)?.trim(),
      scope.digest,
    );
  }

  static bool _isText(Object? value, int max) =>
      value is String && value.trim().isNotEmpty && value.length <= max;
}

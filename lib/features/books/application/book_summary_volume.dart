part of 'book_summary_synthesis.dart';

typedef BookSummarySegmentResult = ({
  BookSummarySynthesis scope,
  BookSummarySynthesisAnswer answer,
});

typedef ReadSavedBookSummary =
    Future<BookSummarySynthesisAnswer?> Function(BookSummarySynthesis scope);

/// The volume's original chapter boundaries and the ranges the reader can merge.
final class BookSummaryVolumeGroup {
  BookSummaryVolumeGroup._(this._windows, this.children);

  static const partsPerRequest = 3;
  final List<BookSummarySynthesis> _windows;
  final List<BookSummaryVolumeGroup> children;

  BookSummarySynthesis? get segment =>
      children.isEmpty ? _windows.single : null;
  late final section = BookSummarySection(
    _windows.first.section.first,
    _windows.last.section.last,
    _windows.every(
          (scope) => scope.section.volume == _windows.first.section.volume,
        )
        ? _windows.first.section.volume
        : '',
  );
  late final hasMaterial = _windows.any((scope) => scope.covered.isNotEmpty);

  static BookSummaryVolumeGroup plan(List<BookSummarySynthesis> windows) {
    if (windows.isEmpty) throw ArgumentError.value(windows, 'windows');
    var groups = [
      for (final window in windows)
        BookSummaryVolumeGroup._([window], const []),
    ];
    while (groups.length > 1) {
      groups = [
        for (var first = 0; first < groups.length; first += partsPerRequest)
          _combine(
            groups.sublist(
              first,
              math.min(groups.length, first + partsPerRequest),
            ),
          ),
      ];
    }
    return groups.single;
  }

  static BookSummaryVolumeGroup _combine(List<BookSummaryVolumeGroup> groups) =>
      groups.length == 1
      ? groups.single
      : BookSummaryVolumeGroup._([
          for (final group in groups) ...group._windows,
        ], List.unmodifiable(groups));

  Future<BookSummarySynthesis> prepare(ReadSavedBookSummary readSaved) async {
    if (segment case final scope?) return scope;
    final inputs = await _inputs(readSaved);
    if (inputs.length < 2) {
      throw FormatException('本范围有 ${inputs.length} 段可用的模型要点，请先完成至少两段综合');
    }
    return _rollup(inputs);
  }

  Future<List<BookSummarySegmentResult>> _inputs(
    ReadSavedBookSummary readSaved,
  ) async {
    final inputs = <BookSummarySegmentResult>[];
    for (final part in children) {
      final saved = await part._saved(readSaved);
      if (saved != null) inputs.add(saved);
    }
    return inputs;
  }

  Future<BookSummarySegmentResult?> _saved(
    ReadSavedBookSummary readSaved,
  ) async {
    if (!hasMaterial) return null;
    var scope = segment;
    if (scope == null) {
      final inputs = await _inputs(readSaved);
      if (inputs.length < 2) return inputs.firstOrNull;
      scope = _rollup(inputs);
    }
    final answer = await readSaved(scope);
    if (answer == null || answer.points.isEmpty) return null;
    if (answer._scopeDigest != scope.digest) {
      throw const FormatException('分段要点与当前章节范围不符');
    }
    return (scope: scope, answer: answer);
  }

  BookSummarySynthesis _rollup(List<BookSummarySegmentResult> inputs) {
    final sources = _citedSegmentSources(inputs);
    final included = {for (final item in sources.values) item.chapter.number};
    return BookSummarySynthesis._(
      section,
      [for (final window in _windows) ...window.unavailable],
      [for (final window in _windows) ...window.pending],
      [
        for (final window in _windows)
          for (final chapter in window.covered)
            if (included.contains(chapter.number)) chapter,
      ],
      segments: List.unmodifiable(inputs),
      notIncluded: List.unmodifiable([
        for (final window in _windows)
          for (final chapter in window.covered)
            if (!included.contains(chapter.number)) chapter.number,
      ]),
    );
  }
}

Map<String, BookSummarySectionPoint> _citedSegmentSources(
  List<BookSummarySegmentResult> segments,
) => {
  for (final segment in segments)
    for (final point in segment.answer.points)
      for (final id in point.sources) id: segment.scope.sources[id]!,
};

Map<String, Object> _segmentWire(BookSummarySegmentResult segment) => {
  'first': segment.scope.section.first,
  'last': segment.scope.section.last,
  'points': [
    for (final point in segment.answer.points)
      {'text': point.text, 'sources': point.sources},
  ],
  'limitations': ?segment.answer.limitations,
};

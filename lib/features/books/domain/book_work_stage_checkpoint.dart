import 'dart:convert';

part 'book_work_stage_links.dart';

typedef BookWorkStageMember = ({String chapter, String revision});
typedef BookWorkStageFactKey = ({String chapter, String id});
typedef BookWorkStageFactUse = ({
  String chapter,
  String id,
  String digest,
  int targetMask,
});
typedef BookWorkStageReview = ({String title, String summary, int pending});
typedef BookWorkStageInputs = ({
  String? stage,
  List<BookWorkStageMember> chapters,
  List<BookWorkStageFactUse> facts,
});
typedef BookWorkStageCheckpointRef = ({
  String revision,
  int version,
  BookWorkStageCheckpoint checkpoint,
});
typedef BookWorkStageMaterial = ({
  String revision,
  int version,
  String title,
  String summary,
  int pending,
  List<int> chapters,
});

/// The accepted part of a stage and the exact chapter revisions it describes.
final class BookWorkStageCheckpoint {
  BookWorkStageCheckpoint(
    this.review,
    Iterable<BookWorkStageMember> members, {
    BookWorkStageInputs? inputs,
    this.links,
  }) : members = List.unmodifiable(members),
       inputs = inputs == null
           ? null
           : (
               stage: inputs.stage,
               chapters: List.unmodifiable(inputs.chapters),
               facts: List.unmodifiable(inputs.facts),
             ) {
    if (!_validText(review.title, 160) ||
        !_validText(review.summary, maxSummaryLength) ||
        review.pending < 0 ||
        review.pending > 512 ||
        this.members.isEmpty ||
        !_validMembers(this.members, maxChapters)) {
      throw _invalid;
    }
    if (this.inputs case (:final stage, :final chapters, :final facts)
        when (stage == null
                ? chapters.isEmpty && facts.isEmpty
                : !isRevision(stage)) ||
            !_validMembers(chapters, maxInputChapters) ||
            !_validFacts(facts, this.members.length) ||
            chapters.any(
              (input) =>
                  this.members.any((member) => member.chapter == input.chapter),
            )) {
      throw _invalid;
    }
    links?._validate(this.members, this.inputs?.chapters ?? const []);
  }

  static const maxChapters = 12;
  static const maxInputChapters = 4;
  static const _maxInputFacts = 2048;
  static const maxSummaryLength = 1200;
  static const _invalid = FormatException('阶段汇总或其章节引用无效');
  static final _digest = RegExp(r'^[0-9a-f]{64}$');

  static bool isRevision(String value) => _digest.hasMatch(value);

  final BookWorkStageReview review;
  final List<BookWorkStageMember> members;
  final BookWorkStageInputs? inputs;
  final BookWorkStageLinks? links;

  bool includesPinnedChapters(
    Iterable<String> chapters,
    String? Function(String) revisionOf,
  ) {
    final previous = {
      for (final member in members) member.chapter: member.revision,
    };
    return chapters.every(
      (id) => previous[id] != null && previous[id] == revisionOf(id),
    );
  }

  List<Object> toJson() => [
    review.title,
    review.summary,
    review.pending,
    _encodeMembers(members),
    if (inputs case final value?)
      _encodeInputs(value)
    else if (links != null)
      const [],
    if (links case final value?) value._encode(),
  ];

  factory BookWorkStageCheckpoint.fromJson(Object? value) {
    if (value case [
      final String title,
      final String summary,
      final int pending,
      final List members,
      ...final extra,
    ] when members.isNotEmpty && members.length <= maxChapters) {
      final (inputs, links) = switch (extra) {
        [] => (null, null),
        [final List raw] => (_decodeInputs(raw), null),
        [final List raw, final List scoped] => (
          raw.isEmpty ? null : _decodeInputs(raw),
          BookWorkStageLinks._decode(scoped),
        ),
        _ => throw _invalid,
      };
      return BookWorkStageCheckpoint(
        (title: title, summary: summary, pending: pending),
        _decodeMembers(members),
        inputs: inputs,
        links: links,
      );
    }
    throw _invalid;
  }

  static List<Object?> _encodeInputs(BookWorkStageInputs inputs) => [
    inputs.stage,
    _encodeMembers(inputs.chapters),
    if (inputs.facts.isNotEmpty)
      [
        for (final fact in inputs.facts)
          [fact.chapter, fact.id, fact.digest, fact.targetMask],
      ],
  ];

  static BookWorkStageInputs _decodeInputs(List raw) => switch (raw) {
    [final String? stage, final List chapters, ...final facts]
        when chapters.length <= maxInputChapters =>
      (
        stage: stage,
        chapters: _decodeMembers(chapters).toList(),
        facts: _decodeFacts(facts),
      ),
    _ => throw _invalid,
  };

  static List<BookWorkStageFactUse> _decodeFacts(List extra) => switch (extra) {
    [] => const [],
    [final List facts]
        when facts.isNotEmpty && facts.length <= _maxInputFacts =>
      [
        for (final value in facts)
          switch (value) {
            [
              final String chapter,
              final String id,
              final String digest,
              final int mask,
            ] =>
              (chapter: chapter, id: id, digest: digest, targetMask: mask),
            _ => throw _invalid,
          },
      ],
    _ => throw _invalid,
  };

  static bool _validFacts(List<BookWorkStageFactUse> facts, int members) =>
      facts.length <= _maxInputFacts &&
      {for (final fact in facts) (fact.chapter, fact.id)}.length ==
          facts.length &&
      facts.every(
        (fact) =>
            _validText(fact.chapter, 100) &&
            isRevision(fact.id) &&
            isRevision(fact.digest) &&
            fact.targetMask > 0 &&
            fact.targetMask < (1 << members),
      );

  static List<List<String>> _encodeMembers(List<BookWorkStageMember> members) =>
      [
        for (final member in members) [member.chapter, member.revision],
      ];

  static Iterable<BookWorkStageMember> _decodeMembers(List values) =>
      values.map(
        (value) => switch (value) {
          [final String chapter, final String revision] => (
            chapter: chapter,
            revision: revision,
          ),
          _ => throw _invalid,
        },
      );

  static bool _validMembers(List<BookWorkStageMember> members, int limit) =>
      members.length <= limit &&
      members.map((member) => member.chapter).toSet().length ==
          members.length &&
      members.every(
        (member) =>
            _validText(member.chapter, 100) && isRevision(member.revision),
      );

  static bool _validText(String text, int limit) =>
      text.trim().isNotEmpty &&
      text.length <= limit &&
      !text.contains('\u0000') &&
      utf8.decode(utf8.encode(text)) == text;
}

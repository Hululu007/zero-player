part of 'book_work_stage_checkpoint.dart';

typedef BookWorkStageChapterUse = ({
  BookWorkStageMember member,
  int targetMask,
});

/// Dependencies within this adoption and the retained chapters used by it.
final class BookWorkStageLinks {
  BookWorkStageLinks({
    Iterable<int> predecessors = const [],
    Iterable<BookWorkStageChapterUse> chapters = const [],
    this.repairs,
  }) : predecessors = List.unmodifiable(predecessors),
       chapters = List.unmodifiable(chapters);

  final List<int> predecessors;
  final List<BookWorkStageChapterUse> chapters;
  final String? repairs;

  bool get isEmpty =>
      predecessors.every((mask) => mask == 0) &&
      chapters.isEmpty &&
      repairs == null;

  int includeDependents(int affected) {
    for (final (index, sources) in predecessors.indexed) {
      if ((affected & sources) != 0) affected |= 1 << index;
    }
    return affected;
  }

  void _validate(
    List<BookWorkStageMember> members,
    List<BookWorkStageMember> shared,
  ) {
    const invalid = BookWorkStageCheckpoint._invalid;
    final length = members.length;
    if (isEmpty ||
        (repairs != null && !BookWorkStageCheckpoint.isRevision(repairs!)) ||
        (predecessors.isNotEmpty &&
            (predecessors.length != length ||
                predecessors.indexed.any(
                  (entry) => entry.$2 < 0 || entry.$2 >= (1 << entry.$1),
                ))) ||
        !BookWorkStageCheckpoint._validMembers([
          for (final item in chapters) item.member,
        ], BookWorkStageCheckpoint.maxInputChapters * length)) {
      throw invalid;
    }
    final used = {
      for (final item in [...members, ...shared]) item.chapter,
    };
    final counts = List.filled(length, shared.length);
    for (final use in chapters) {
      if (used.contains(use.member.chapter) ||
          use.targetMask <= 0 ||
          use.targetMask >= (1 << length)) {
        throw invalid;
      }
      for (var i = 0; i < length; i++) {
        if ((use.targetMask & (1 << i)) != 0 &&
            ++counts[i] > BookWorkStageCheckpoint.maxInputChapters) {
          throw invalid;
        }
      }
    }
  }

  List<Object?> _encode() => [
    repairs,
    predecessors,
    for (final use in chapters)
      [use.member.chapter, use.member.revision, use.targetMask],
  ];

  factory BookWorkStageLinks._decode(List raw) {
    const invalid = BookWorkStageCheckpoint._invalid;
    if (raw case [final String? repairs, final List predecessors, ...final uses]
        when predecessors.length <= BookWorkStageCheckpoint.maxChapters &&
            predecessors.every((value) => value is int) &&
            uses.length <=
                BookWorkStageCheckpoint.maxChapters *
                    BookWorkStageCheckpoint.maxInputChapters) {
      return BookWorkStageLinks(
        repairs: repairs,
        predecessors: predecessors.cast<int>(),
        chapters: [
          for (final item in uses)
            switch (item) {
              [
                final String chapter,
                final String revision,
                final int targetMask,
              ] =>
                (
                  member: (chapter: chapter, revision: revision),
                  targetMask: targetMask,
                ),
              _ => throw invalid,
            },
        ],
      );
    }
    throw invalid;
  }

  bool precedeTargets(List<int> targets, int? Function(String) position) {
    if (predecessors.isNotEmpty && predecessors.length != targets.length) {
      return false;
    }
    for (final (index, sources) in predecessors.indexed) {
      if (!_precedes(
        sources,
        targets.length,
        (prior) => targets[prior] < targets[index],
      )) {
        return false;
      }
    }
    for (final use in chapters) {
      final source = position(use.member.chapter);
      if (source == null ||
          !_precedes(
            use.targetMask,
            targets.length,
            (index) => source < targets[index],
          )) {
        return false;
      }
    }
    return true;
  }

  static bool _precedes(int mask, int length, bool Function(int) allowed) {
    if (mask < 0 || mask >= (1 << length)) return false;
    for (var index = 0; mask != 0; index++, mask >>= 1) {
      if ((mask & 1) != 0 && !allowed(index)) return false;
    }
    return true;
  }
}

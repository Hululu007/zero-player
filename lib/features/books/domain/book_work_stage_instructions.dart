/// Reader instructions saved with the selected writing stage.
final class BookWorkStageInstructions {
  const BookWorkStageInstructions.empty() : stage = '', chapters = const {};

  factory BookWorkStageInstructions({
    String stage = '',
    Map<int, String> chapters = const {},
  }) {
    final direction = stage.trim();
    if (direction.length > maxStageLength) {
      throw const FormatException('阶段写作要求超过长度上限');
    }
    final goals = <int, String>{};
    for (final entry in chapters.entries) {
      final goal = entry.value.trim();
      if (goal.isEmpty) continue;
      if (entry.key < 1 || goal.length > maxChapterLength) {
        throw FormatException('第 ${entry.key} 章的写作目标无效或超过长度上限');
      }
      goals[entry.key] = goal;
    }
    return BookWorkStageInstructions._(direction, Map.unmodifiable(goals));
  }

  const BookWorkStageInstructions._(this.stage, this.chapters);

  static const maxStageLength = 1000;
  static const maxChapterLength = 500;
  final String stage;
  final Map<int, String> chapters;

  bool get isEmpty => stage.isEmpty && chapters.isEmpty;

  factory BookWorkStageInstructions.fromJson(Object? raw, int chapterCount) {
    const invalid = FormatException('阶段写作要求记录损坏');
    if (raw case {
      'stage': final String stage,
      'chapters': final List entries,
    } when entries.length <= chapterCount) {
      final chapters = <int, String>{};
      for (final entry in entries) {
        if (entry case [
          final int chapter,
          final String goal,
        ] when !chapters.containsKey(chapter)) {
          chapters[chapter] = goal;
        } else {
          throw invalid;
        }
      }
      return BookWorkStageInstructions(stage: stage, chapters: chapters);
    }
    throw invalid;
  }

  Map<String, Object> toJson() => {
    'stage': stage,
    'chapters': [
      for (final chapter in chapters.keys.toList()..sort())
        [chapter, chapters[chapter]!],
    ],
  };

  Map<String, String> forChapter(int chapter) => {
    if (stage.isNotEmpty) 'stage': stage,
    'chapter': ?chapters[chapter],
  };

  void checkText(void Function(String) check) {
    if (stage.isNotEmpty) check(stage);
    chapters.values.forEach(check);
  }
}

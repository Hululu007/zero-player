import 'dart:convert';

import '../domain/book_story_entry.dart';
import '../domain/book_text_version.dart';
import '../domain/book_work_stage_checkpoint.dart';
import 'book_chapter_variants.dart';

typedef BookWorkTrialFact = ({BookWorkStoryNote note, bool historical});
typedef BookWorkAdoptedChange = ({
  int number,
  String title,
  String revision,
  String before,
  String after,
  String? stageSummary,
});
typedef _AdoptedMaterial = ({
  int number,
  Map<String, Object> row,
  String? summary,
});

/// The exact story material approved for a single trial in a pinned edition.
final class BookWorkTrialContext {
  BookWorkTrialContext._(
    this.json,
    this.facts,
    this.unchecked,
    this.uncheckedLocked,
    this.overBudget,
    this.withoutNotes,
    this.adoptedChanges,
    this.previousAdoption,
    this._hasStageSummary,
    this._hasPreviousStage,
  );

  static const maxCharacters = 6000;
  static const maxAdoptedChapters = BookWorkStageCheckpoint.maxInputChapters;
  static const _earlierMaterialsOverBudget = FormatException(
    '所选前文材料超过上限，请减少改写片段或调整阶段汇总选择',
  );

  final String json;
  final List<BookWorkTrialFact> facts;
  final List<BookWorkAdoptedChange> adoptedChanges;
  final BookWorkAdoptedChange? previousAdoption;
  final int unchecked, uncheckedLocked, overBudget, withoutNotes;
  final bool _hasStageSummary, _hasPreviousStage;
  late final String digest = versionTextDigest(json);

  String appendTo(String prompt) =>
      '$prompt\n\n分支设定资料仅限以下章节。区分当前事实、角色认知与过往依据。'
      '${previousAdoption != null ? '以前章采用后正文为衔接依据。' : ''}'
      '${adoptedChanges.isEmpty ? '' : '采用后片段是所选前文章节的改写。按相关性承接变化，原片段仅供对照。'}'
      '${_hasStageSummary ? '阶段章摘要来自已采用稿，用于衔接情节。以本次可见正文和已核对设定为准。' : ''}'
      '${_hasPreviousStage ? '阶段汇总用于承接前一阶段。采用时的待核对项不可当作已确认设定。' : ''}'
      '未核对的内容不作为既定情节。沿用原叙述视角、节奏和称谓，读者另有指定时按其要求。\n$json';

  static BookWorkTrialContext select(
    BookWorkStoryIndex story, {
    required int first,
    required int through,
    required Set<String> chapterIds,
    BookWorkAdoptedChange? previousAdoption,
    List<BookWorkAdoptedChange> adoptedChanges = const [],
    int? firstTargetChapter,
    BookWorkStageMaterial? previousStage,
  }) {
    final target = firstTargetChapter ?? through;
    _validateAdoptedScope(
      first,
      through,
      target,
      previousAdoption,
      adoptedChanges,
      previousStage,
    );
    bool current(BookStoryEntry entry) => entry.lastActiveChapter >= target;
    final facts = _factsInRange(story, chapterIds, through);
    final known = {
      for (final note in facts)
        if (note.review.checked) note.entry.id: note,
    };
    final roots = [
      for (final locked in [true, false])
        for (final note in facts)
          if (note.entry.locked == locked && current(note.entry)) note,
    ];
    final rows = <Map<String, Object>>[];
    final earlier = adoptedChanges.map(_adoptedMaterial).toList();
    final previous = previousAdoption == null
        ? null
        : _adoptedMaterial(previousAdoption);
    final selected = <BookWorkTrialFact>[];
    final included = <String>{};
    var unchecked = 0;
    var uncheckedLocked = 0;
    var overBudget = 0;
    String encode() => jsonEncode({
      'startChapter': first,
      'throughChapter': through,
      'firstTargetChapter': ?firstTargetChapter,
      'chaptersWithoutNotes': story.withoutNotes,
      'facts': rows,
      'previousAdoption': ?previous?.row,
      if (earlier.isNotEmpty)
        'adoptedChanges': [for (final item in earlier) item.row],
      if (previousStage != null) 'previousStage': _stageMaterial(previousStage),
    });
    var characters = encode().length;
    if (characters > maxCharacters) throw _earlierMaterialsOverBudget;
    for (final root in roots) {
      if (included.contains(root.entry.id)) continue;
      final required = _additions(root.entry.id, known, included);
      if (required == null) {
        unchecked++;
        if (root.entry.locked) uncheckedLocked++;
        continue;
      }
      final additions = [
        for (final note in required)
          (note: note, historical: !current(note.entry)),
      ];
      final encodedRows = [
        for (final item in additions)
          _row(item.note, item.historical, timed: firstTargetChapter != null),
      ];
      final growth = encodedRows.fold<int>(
        rows.isEmpty ? -1 : 0,
        (length, row) => length + jsonEncode(row).length + 1,
      );
      if (characters + growth > maxCharacters) {
        if (root.entry.locked) {
          throw const FormatException('锁定设定超过本次材料上限，请缩小查阅范围或减少前文变更');
        }
        overBudget++;
        continue;
      }
      characters += growth;
      rows.addAll(encodedRows);
      selected.addAll(additions);
      included.addAll(required.map((note) => note.entry.id));
    }
    final hasSummary = _includeStageSummaries(earlier, previous, encode);
    return BookWorkTrialContext._(
      encode(),
      List.unmodifiable(selected),
      unchecked,
      uncheckedLocked,
      overBudget,
      story.withoutNotes,
      List.unmodifiable(adoptedChanges),
      previousAdoption,
      hasSummary,
      previousStage != null,
    );
  }

  static void _validateAdoptedScope(
    int first,
    int through,
    int target,
    BookWorkAdoptedChange? previous,
    List<BookWorkAdoptedChange> chapters,
    BookWorkStageMaterial? stage,
  ) {
    bool precedes(int number) => number >= 1 && number < target;
    if (target < first ||
        target > through ||
        chapters.length > maxAdoptedChapters ||
        (previous != null && !precedes(previous.number)) ||
        chapters.any((change) => !precedes(change.number)) ||
        stage != null && stage.chapters.any((number) => !precedes(number))) {
      throw const FormatException('前文改写超出本次允许的章节');
    }
  }

  static bool _includeStageSummaries(
    List<_AdoptedMaterial> chapters,
    _AdoptedMaterial? previous,
    String Function() encode,
  ) {
    bool add(_AdoptedMaterial item) {
      final summary = item.summary;
      if (summary == null) return false;
      item.row['stageSummary'] = summary;
      if (encode().length <= maxCharacters) return true;
      item.row.remove('stageSummary');
      return false;
    }

    var included = previous != null && add(previous);
    final laterFirst = chapters.toList()
      ..sort((a, b) => b.number.compareTo(a.number));
    for (final item in laterFirst) {
      if (add(item)) included = true;
    }
    return included;
  }

  static List<BookWorkStoryNote> _factsInRange(
    BookWorkStoryIndex story,
    Set<String> chapterIds,
    int through,
  ) {
    final facts = [
      for (final note in story.notes)
        if (chapterIds.contains(note.chapter.id) &&
            note.entry.kind == BookStoryEntryKind.fact &&
            note.entry.visibleThrough(through))
          note,
    ];
    final ids = <String>{};
    if (facts.any((note) => !ids.add(note.entry.id))) {
      throw const FormatException('所选范围包含重复的设定引用');
    }
    return facts;
  }

  static _AdoptedMaterial _adoptedMaterial(BookWorkAdoptedChange change) => (
    number: change.number,
    row: {
      'chapter': change.number,
      'title': change.title,
      'revision': change.revision,
      'before': change.before,
      'after': change.after,
    },
    summary: change.stageSummary,
  );

  static Map<String, Object> _stageMaterial(BookWorkStageMaterial stage) => {
    'version': stage.version,
    'title': stage.title,
    'chapters': stage.chapters,
    'summary': stage.summary,
    'pendingAtAdoption': stage.pending,
  };

  static List<BookWorkStoryNote>? _additions(
    String id,
    Map<String, BookWorkStoryNote> known,
    Set<String> included,
  ) {
    final additions = <BookWorkStoryNote>[];
    final seen = <String>{};
    final pending = [id];
    while (pending.isNotEmpty) {
      final key = pending.removeLast();
      if (included.contains(key) || !seen.add(key)) continue;
      final note = known[key];
      if (note == null) return null;
      additions.add(note);
      pending.addAll(note.entry.dependencies.keys);
    }
    return additions;
  }

  static Map<String, Object> _row(
    BookWorkStoryNote note,
    bool historical, {
    required bool timed,
  }) {
    final entry = note.entry;
    return {
      'chapter': note.chapter.title,
      'subject': entry.subject,
      if (entry.entity.isNotEmpty) 'entity': entry.entity,
      if (entry.aliases.isNotEmpty) 'aliases': entry.aliases,
      'property': entry.property,
      if (entry.perspective.isNotEmpty) 'perspective': entry.perspective,
      'content': entry.content,
      'locked': entry.locked,
      if (timed)
        'activeChapters': [
          entry.activeChapters?.first ?? 1,
          entry.lastActiveChapter,
        ],
      if (historical) 'historicalEvidence': true,
    };
  }
}

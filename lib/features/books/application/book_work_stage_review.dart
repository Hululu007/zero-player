part of 'book_work_stage_run.dart';

typedef BookWorkStageIssue = ({int chapter, String title, String detail});

typedef _StageObservation = ({int number, BookStoryEntry entry, String quote});

String _stageSummaryExcerpt(String text, int limit) {
  if (text.length <= limit) return text;
  var end = limit - 1;
  if (!versionTextBoundary(text, end)) end--;
  return '${text.substring(0, end)}…';
}

List<String> _stageCheckpoint(
  BookWorkStagePlan plan,
  BookWorkStageChapter chapter,
  List<BookWorkStageIssue> issues,
) {
  final pending = issues.where((item) => item.chapter == chapter.number);
  if (pending.isEmpty) return const [];
  final text = [
    '${plan.outline.entry.subject} · ${plan.scope.chapterLabel}',
    for (final item in pending) '${item.title} · ${item.detail}',
  ].join('\n');
  final sections = <String>[];
  for (var start = 0; start < text.length;) {
    var end = (start + 3000).clamp(start, text.length);
    if (!versionTextBoundary(text, end)) end--;
    final part = text.substring(start, end).trim();
    if (part.isNotEmpty) sections.add(part);
    start = end;
  }
  return List.unmodifiable(sections);
}

List<BookWorkStageIssue> _stageIssues(
  BookWorkStagePlan plan,
  Map<int, BookWorkStageDraft> drafts,
  Set<int> numbers,
) {
  final chapters = plan.chapters.where((item) => numbers.contains(item.number));
  final observations = [
    for (final item in chapters)
      if (drafts[item.number] case final draft?)
        for (final (index, fact) in draft.facts.indexed)
          (
            number: item.number,
            entry: fact.entry.identify(
              'stage-${item.number}-$index',
              fact.evidence.displayVersion,
              activeChapters: (first: item.number, last: null),
            ),
            quote: fact.evidence.quote,
          ),
  ];
  return List.unmodifiable([
    for (final item in chapters)
      if (drafts[item.number] case final draft?) ...[
        for (final issue in draft.unresolved)
          (chapter: item.number, title: '待核对', detail: issue),
        if (draft.facts.isEmpty)
          (chapter: item.number, title: '待核对', detail: '阶段稿没有返回可引用的事实'),
        if (item.facts.withoutNotes > 0 ||
            item.facts.overBudget > 0 ||
            item.facts.unchecked > 0)
          (
            chapter: item.number,
            title: '设定覆盖待核对',
            detail:
                '${item.facts.withoutNotes} 章缺少记录 · ${item.facts.unchecked} 条未核对 · '
                '${item.facts.overBudget} 条超出本次材料上限',
          ),
        if (_hasUnverifiedOutlineDependency(plan, item))
          (chapter: item.number, title: '依赖待核对', detail: '已有提纲引用尚未在本次材料中核实'),
        ..._observationIssues(item, observations),
      ],
  ]);
}

bool _hasUnverifiedOutlineDependency(
  BookWorkStagePlan plan,
  BookWorkStageChapter chapter,
) {
  final references = plan.outline.entry.dependencies;
  if (references.isEmpty) return false;
  final verified = {
    for (final item in chapter.facts.facts)
      item.note.entry.id: item.note.entry.digest,
  };
  return references.entries.any((item) => verified[item.key] != item.value);
}

Iterable<BookWorkStageIssue> _observationIssues(
  BookWorkStageChapter chapter,
  List<_StageObservation> stage,
) sync* {
  final known = [
    for (final fact in chapter.facts.facts)
      if (!fact.historical) fact.note.entry,
  ];
  final reports = reviewBookStory([
    for (final entry in known) (entry: entry, revision: entry.revision),
    for (final item in stage)
      (entry: item.entry, revision: item.entry.revision),
  ]);
  final related = [...known, ...stage.map((item) => item.entry)];
  for (final observation in stage.where(
    (item) => item.number == chapter.number,
  )) {
    final entry = observation.entry;
    final report = reports[entry.id]!;
    final conflict = related.where((other) => storyFactsConflict(entry, other));
    final evidence =
        conflict.where((other) => other.locked).firstOrNull ??
        conflict.firstOrNull;
    if (evidence != null) {
      yield (
        chapter: chapter.number,
        title: evidence.locked ? '与锁定设定可能冲突' : '设定可能冲突',
        detail:
            '${entry.displayTitle} · ${observation.quote}\n已有依据或同阶段稿 · ${evidence.content}',
      );
    } else if (report.identityNeedsReview) {
      yield (
        chapter: chapter.number,
        title: '同名待核对',
        detail: '${entry.displayTitle} · ${observation.quote}',
      );
    }
  }
}

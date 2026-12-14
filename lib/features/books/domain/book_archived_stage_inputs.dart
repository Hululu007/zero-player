part of 'book_work_archive.dart';

typedef _StageHistoryVisit = ({
  int index,
  bool leaving,
  ArchivedWorkChange? previous,
});

void _validateArchivedStageInputs(
  ArchivedWorkBranch branch,
  Map<String, BookWorkStageCheckpoint> checkpoints,
  Map<String, ArchivedStageSummary> summaries,
) {
  final history = branch.history;
  final children = List.generate(history.length + 1, (_) => <int>[]);
  final positions = <String, int>{};
  final beforeStages = <int, BookWorkStageCheckpoint>{};
  for (final (index, change) in history.indexed) {
    final parent = change.restoredFrom == null
        ? index - 1
        : positions[change.restoredFrom] ?? (throw BookWorkArchive._invalid);
    children[parent + 1].add(index);
    positions[change.id] = index;
    if (checkpoints[change.id] case final stage?
        when stage.inputs?.facts.isNotEmpty == true ||
            stage.links?.repairs != null) {
      final start = index + 1 - stage.members.length;
      if (beforeStages.containsKey(start)) throw BookWorkArchive._invalid;
      beforeStages[start] = stage;
    }
  }
  final chapterOrder = {
    for (final (index, item) in branch.chapters.indexed) item.id: index,
  };
  final revisions = <String, ArchivedWorkChange>{};
  final stages = <String>{};
  final pending = <_StageHistoryVisit>[];
  void addChildren(int parent) {
    for (final child in children[parent + 1]) {
      pending.add((index: child, leaving: false, previous: null));
    }
  }

  // Each restore edge starts from its effective edition. Walking that tree
  // reuses one chapter map and keeps the previously adopted stages on the path.
  addChildren(-1);
  while (pending.isNotEmpty) {
    final visit = pending.removeLast();
    final change = history[visit.index];
    if (change.restoredFrom != null) {
      addChildren(visit.index);
      continue;
    }
    final stage = checkpoints[change.id];
    if (visit.leaving) {
      stages.remove(change.id);
      if (visit.previous case final previous?) {
        revisions[change.chapter] = previous;
      } else {
        revisions.remove(change.chapter);
      }
      continue;
    }
    if (beforeStages[visit.index] case final starting?) {
      _validateArchivedStageFacts(starting, chapterOrder, revisions);
      _validateArchivedStageRepair(starting, checkpoints, revisions, stages);
    }
    pending.add((
      index: visit.index,
      leaving: true,
      previous: revisions[change.chapter],
    ));
    revisions[change.chapter] = change;
    if (stage != null) {
      _validateArchivedStageSelection(
        stage,
        checkpoints,
        chapters: chapterOrder,
        current: revisions,
        stages: stages,
      );
      _validateArchivedStageLinks(stage, chapterOrder, revisions, summaries);
      stages.add(change.id);
    }
    addChildren(visit.index);
  }
}

void _validateArchivedStageLinks(
  BookWorkStageCheckpoint stage,
  Map<String, int> chapters,
  Map<String, ArchivedWorkChange> current,
  Map<String, ArchivedStageSummary> summaries,
) {
  final links = stage.links;
  if (links == null) return;
  const invalid = BookWorkArchive._invalid;
  final numbers = [
    for (final member in stage.members) chapters[member.chapter]!,
  ];
  if (!links.precedeTargets(numbers, (id) => chapters[id])) throw invalid;
  for (final use in links.chapters) {
    final source = current[use.member.chapter];
    if (source == null ||
        source.chapterRevision != use.member.revision ||
        source.modified == source.original &&
            summaries[source.chapterRevision] == null) {
      throw invalid;
    }
  }
}

void _validateArchivedStageRepair(
  BookWorkStageCheckpoint stage,
  Map<String, BookWorkStageCheckpoint> checkpoints,
  Map<String, ArchivedWorkChange> current,
  Set<String> previous,
) {
  if (stage.links?.repairs case final revision?
      when !previous.contains(revision) ||
          !checkpoints[revision]!.includesPinnedChapters(
            stage.members.map((item) => item.chapter),
            (id) => current[id]?.chapterRevision,
          )) {
    throw BookWorkArchive._invalid;
  }
}

void _validateArchivedStageSelection(
  BookWorkStageCheckpoint stage,
  Map<String, BookWorkStageCheckpoint> checkpoints, {
  required Map<String, int> chapters,
  required Map<String, ArchivedWorkChange> current,
  required Set<String> stages,
}) {
  final inputs = stage.inputs;
  if (inputs == null) return;
  final first = stage.members
      .map((item) => chapters[item.chapter]!)
      .reduce((a, b) => a < b ? a : b);
  bool precedes(BookWorkStageMember member) {
    final number = chapters[member.chapter];
    return number != null &&
        number < first &&
        current[member.chapter]?.chapterRevision == member.revision;
  }

  if (!inputs.chapters.every(precedes)) throw BookWorkArchive._invalid;
  if (inputs.stage case final revision?) {
    if (!stages.contains(revision) ||
        !checkpoints[revision]!.members.every(precedes)) {
      throw BookWorkArchive._invalid;
    }
  }
}

void _validateArchivedStageFacts(
  BookWorkStageCheckpoint stage,
  Map<String, int> chapters,
  Map<String, ArchivedWorkChange> current,
) {
  final notes = <String, Map<String, BookStoryEntry>>{};
  for (final use in stage.inputs?.facts ?? const <BookWorkStageFactUse>[]) {
    final source = current[use.chapter];
    final chapter = chapters[use.chapter];
    if (source == null || chapter == null) throw BookWorkArchive._invalid;
    final entries = notes.putIfAbsent(
      use.chapter,
      () => {for (final note in source.notes) note.id: note},
    );
    final entry = entries[use.id];
    if (entry == null ||
        entry.kind != BookStoryEntryKind.fact ||
        !entry.checked ||
        entry.revision != source.chapterRevision ||
        entry.digest != use.digest) {
      throw BookWorkArchive._invalid;
    }
    for (final (index, member) in stage.members.indexed) {
      if ((use.targetMask & (1 << index)) == 0) continue;
      final target = chapters[member.chapter]!;
      if (chapter > target || !entry.visibleThrough(target + 1)) {
        throw BookWorkArchive._invalid;
      }
    }
  }
}

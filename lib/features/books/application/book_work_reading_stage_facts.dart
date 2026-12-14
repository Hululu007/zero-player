part of 'book_work_reading.dart';

typedef BookWorkStageFactIssue = ({
  BookWorkStageFactUse use,
  int chapter,
  String? title,
  List<int> targets,
});
typedef BookWorkStageFactComparison = ({
  int chapter,
  BookStoryEntry? Function() previous,
  BookStoryEntry? Function() current,
});

Map<BookWorkStageFactKey, BookStoryEntry> _archivedStageFacts(
  Map<String, ArchivedWorkChange> edits,
  List<BookWorkStageCheckpointRef> checkpoints,
) {
  final wanted = <String, Set<String>>{};
  for (final item in checkpoints) {
    for (final fact
        in item.checkpoint.inputs?.facts ?? const <BookWorkStageFactUse>[]) {
      wanted.putIfAbsent(fact.chapter, () => {}).add(fact.id);
    }
  }
  return {
    for (final source in wanted.entries)
      for (final note in edits[source.key]?.notes ?? const <BookStoryEntry>[])
        if (source.value.contains(note.id))
          (chapter: source.key, id: note.id): note,
  };
}

extension BookWorkReadingStageFacts on BookWorkReading {
  List<BookWorkStageFactUse> _changedStageFacts(
    BookWorkStageCheckpoint checkpoint,
  ) {
    final facts = checkpoint.inputs?.facts;
    if (facts == null || facts.isEmpty) return const [];
    final members = {for (final item in checkpoint.members) item.chapter};
    return [
      for (final use in facts)
        if (!_matchesStageFact(use, members)) use,
    ];
  }

  bool _matchesStageFact(BookWorkStageFactUse use, Set<String> members) {
    final source = _stageSources[use.chapter];
    final entry = _stageFacts[(chapter: use.chapter, id: use.id)];
    return source != null &&
        entry != null &&
        entry.kind == BookStoryEntryKind.fact &&
        entry.digest == use.digest &&
        // A stage can intentionally rewrite a chapter whose earlier facts it
        // used. Its own adopted revision is already checked as a member.
        (members.contains(use.chapter) ||
            entry.revision == _evidenceVersions[source.chapter.id]);
  }

  BookStoryEntry? _visibleStageFact(BookWorkStageFactUse use, int before) {
    final source = _stageSources[use.chapter];
    final entry = _stageFacts[(chapter: use.chapter, id: use.id)];
    if (source == null ||
        source.number >= before ||
        entry == null ||
        entry.kind != BookStoryEntryKind.fact ||
        !entry.visibleThrough(before - 1) ||
        visibleStageSummary(source.chapter, entry.searchable) == null) {
      return null;
    }
    return entry;
  }

  List<BookWorkStageFactIssue> _describeStageFactChanges(
    BookWorkStageCheckpoint checkpoint,
    List<BookWorkStageFactUse> affected,
    int before,
  ) => [
    for (final use in affected)
      if (_stageSources[use.chapter] case final source?
          when source.number < before && _stageChapterAllowed(source.chapter))
        (
          use: use,
          chapter: source.number,
          title: _visibleStageFact(use, before)?.displayTitle,
          targets: [
            for (final (index, target) in checkpoint.members.indexed)
              if ((use.targetMask & (1 << index)) != 0)
                _stageSources[target.chapter]!.number,
          ],
        ),
  ];

  Future<BookWorkStageFactComparison> compareStageFact(
    String revision,
    int before,
    BookWorkStageFactUse use,
    CancellationToken token,
  ) async {
    token.check();
    final stage = stageCheckpoint(revision, before);
    final issue = stage?.factChanges
        .where((item) => item.use == use)
        .firstOrNull;
    if (stage == null || issue == null) {
      throw const ContentBlocked('此设定超出当前阶段可查阅范围');
    }
    final original = await _stageOriginalEdition(stage, token);
    token.check();
    BookStoryEntry? previous() {
      final note = original._visibleStageFact(use, before);
      return note?.digest == use.digest ? note : null;
    }

    return (
      chapter: issue.chapter,
      previous: previous,
      current: () => _visibleStageFact(use, before),
    );
  }
}

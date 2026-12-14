part of 'book_work_reading.dart';

typedef BookWorkStageView = ({
  String revision,
  int version,
  String title,
  List<int> chapters,
  bool current,
  bool changedMembers,
  bool changedEarlierChapters,
  List<int> changedEarlierNumbers,
  bool changedEarlierStage,
  bool changedFacts,
  List<BookWorkStageFactIssue> factChanges,
  List<int> repairChapters,
  List<int> liveMembers,
  List<int> changedMemberNumbers,
  String? repairs,
});

typedef _StageReferenceImpact = ({
  int members,
  List<String> earlierChapters,
  bool earlierStage,
  List<BookWorkStageFactUse> facts,
  List<BookWorkStageChapterUse> scopedChapters,
  int affected,
});
typedef BookWorkStageDependencies = ({
  Map<int, List<int>> chapters,
  List<int> shared,
  String? previousStage,
});

extension BookWorkReadingStages on BookWorkReading {
  Iterable<BookWorkStageView> stageCheckpointsBefore(
    int before, {
    bool needsRepair = false,
  }) sync* {
    for (final item in _stageCheckpoints) {
      if (needsRepair && (_stageImpacts[item.revision]?.affected ?? 0) == 0) {
        continue;
      }
      if (_describeStage(item, before) case final stage?) yield stage;
    }
  }

  BookWorkStageView? stageCheckpoint(String revision, int before) {
    final stage = _stagesByRevision[revision];
    return stage == null ? null : _describeStage(stage, before);
  }

  bool stageInputsChangedForChapter(BookChapter chapter) {
    final vault = books.store.vault;
    if (!allowed ||
        !canOpen(chapter) ||
        (vault.isPrivate(book.id) && !vault.unlocked)) {
      return false;
    }
    final id = recovered == null ? chapter.id : chapter.uri.fragment;
    return _chaptersWithChangedStageInputs.contains(id);
  }

  bool _matchesStageMember(BookWorkStageMember member) {
    final source = _stageSources[member.chapter];
    return source != null &&
        _evidenceVersions[source.chapter.id] == member.revision &&
        hasAdopted(source.chapter);
  }

  Map<String, _StageReferenceImpact> _evaluateStageReferences() {
    final seen = <String>{};
    final changes = <String, _StageReferenceImpact>{};
    // Effective history is newest first. Resolve the chosen source before its
    // users, including dependencies farther back than a single stage.
    for (final item in _stageCheckpoints.reversed) {
      final checkpoint = item.checkpoint;
      var changedMembers = 0;
      for (final (index, member) in checkpoint.members.indexed) {
        if (!_matchesStageMember(member)) changedMembers |= 1 << index;
      }
      final earlier = <String>[
        for (final member in checkpoint.inputs?.chapters ?? const [])
          if (!_matchesStageMember(member)) member.chapter,
      ];
      final prior = checkpoint.inputs?.stage;
      final earlierStage =
          prior != null &&
          (!seen.contains(prior) || changes.containsKey(prior));
      final facts = _changedStageFacts(checkpoint);
      final scoped = [
        for (final use
            in checkpoint.links?.chapters ?? const <BookWorkStageChapterUse>[])
          if (!_matchesStageMember(use.member)) use,
      ];
      final all = (1 << checkpoint.members.length) - 1;
      var affected = earlierStage || earlier.isNotEmpty
          ? all
          : facts.fold(0, (mask, use) => mask | use.targetMask) |
                scoped.fold(0, (mask, use) => mask | use.targetMask);
      if (checkpoint.links case final links?) {
        affected = links.includeDependents(affected | changedMembers);
      }
      affected &= ~changedMembers;
      if (changedMembers != 0 ||
          affected != 0 ||
          earlierStage ||
          earlier.isNotEmpty ||
          facts.isNotEmpty ||
          scoped.isNotEmpty) {
        changes[item.revision] = (
          members: changedMembers,
          earlierChapters: earlier,
          earlierStage: earlierStage,
          facts: facts,
          scopedChapters: scoped,
          affected: affected,
        );
      }
      seen.add(item.revision);
    }
    return changes;
  }

  Set<String> _stageInputImpactChapters() {
    final affected = <String>{};
    for (final item in _stageCheckpoints) {
      final impact = _stageImpacts[item.revision];
      if (impact == null) continue;
      for (final (index, member) in item.checkpoint.members.indexed) {
        if ((impact.affected & (1 << index)) != 0) {
          affected.add(member.chapter);
        }
      }
    }
    return affected;
  }

  BookWorkStageView? _describeStage(
    BookWorkStageCheckpointRef item,
    int before,
  ) {
    if (before < 2 || before > chapters.length + 1 || !allowed) return null;
    final numbers = <int>[];
    final review = item.checkpoint.review;
    for (final member in item.checkpoint.members) {
      final source = _stageSources[member.chapter];
      if (source == null ||
          source.number >= before ||
          visibleStageSummary(source.chapter, review.title) == null ||
          visibleStageSummary(source.chapter, review.summary) == null) {
        return null;
      }
      numbers.add(source.number);
    }
    final impact = _stageImpacts[item.revision];
    final earlier = <int>{
      for (final id in [
        ...?impact?.earlierChapters,
        for (final use
            in impact?.scopedChapters ?? const <BookWorkStageChapterUse>[])
          use.member.chapter,
      ])
        if (_stageSources[id] case final source?
            when source.number < before && _stageChapterAllowed(source.chapter))
          source.number,
    };
    final changedMembers = impact?.members ?? 0;
    final targets = impact?.affected ?? 0;
    return (
      revision: item.revision,
      version: item.version,
      title: review.title,
      chapters: List.unmodifiable(numbers.toList()..sort()),
      current: impact == null,
      changedMembers: changedMembers != 0,
      changedEarlierChapters:
          impact?.earlierChapters.isNotEmpty == true ||
          impact?.scopedChapters.isNotEmpty == true,
      changedEarlierNumbers: List.unmodifiable(earlier.toList()..sort()),
      changedEarlierStage: impact?.earlierStage == true,
      changedFacts: impact?.facts.isNotEmpty == true,
      factChanges: _describeStageFactChanges(
        item.checkpoint,
        impact?.facts ?? const [],
        before,
      ),
      repairChapters: _memberNumbers(numbers, targets),
      changedMemberNumbers: _memberNumbers(numbers, changedMembers),
      liveMembers: _memberNumbers(numbers, ~changedMembers),
      repairs: item.checkpoint.links?.repairs,
    );
  }

  List<int> _memberNumbers(List<int> numbers, int mask) => List.unmodifiable(
    [
      for (final (index, number) in numbers.indexed)
        if ((mask & (1 << index)) != 0) number,
    ]..sort(),
  );

  void requireStageRepair(String revision, Iterable<int> numbers) {
    final stage = stageCheckpoint(revision, chapters.length + 1);
    if (stage == null) throw const ContentBlocked('重写来源超出可查阅范围');
    if (stage.current || !numbers.every(stage.liveMembers.contains)) {
      throw const FormatException('阶段或所选采用章已变化，请重新核对重写范围');
    }
  }

  bool missingRepairFacts(
    String revision,
    BookChapter chapter,
    Set<BookWorkStageFactKey> included,
  ) {
    final stage = _stagesByRevision[revision]!.checkpoint;
    final index = stage.members.indexWhere(
      (member) => member.chapter == chapter.id,
    );
    if (index < 0) return true;
    final facts =
        _stageImpacts[revision]?.facts ?? const <BookWorkStageFactUse>[];
    return facts.any(
      (use) =>
          (use.targetMask & (1 << index)) != 0 &&
          !included.contains((chapter: use.chapter, id: use.id)),
    );
  }

  BookWorkStageDependencies repairDependencies(String revision, int before) {
    if (stageCheckpoint(revision, before) == null) throw const ContentBlocked();
    final checkpoint = _stagesByRevision[revision]!.checkpoint;
    final links = checkpoint.links;
    final members = [
      for (final item in checkpoint.members)
        _stageSources[item.chapter]!.number,
    ];
    int? available(String id) {
      final source = _stageSources[id];
      return source != null && _stageChapterAllowed(source.chapter)
          ? source.number
          : null;
    }

    final predecessors = links?.predecessors ?? const <int>[];
    return (
      chapters: {
        for (final (index, number) in members.indexed)
          number: [
            if (index < predecessors.length)
              ..._memberNumbers(members, predecessors[index]),
            for (final use
                in links?.chapters ?? const <BookWorkStageChapterUse>[])
              if ((use.targetMask & (1 << index)) != 0)
                ?available(use.member.chapter),
          ],
      },
      shared: [
        for (final member
            in checkpoint.inputs?.chapters ?? const <BookWorkStageMember>[])
          ?available(member.chapter),
      ],
      previousStage: checkpoint.inputs?.stage,
    );
  }

  bool _stageChapterAllowed(BookChapter chapter) {
    if (!canOpen(chapter)) return false;
    try {
      books.requireBook(book, chapter);
      return true;
    } on ContentBlocked {
      return false;
    }
  }

  void requireStageContinuation(String revision, int before) {
    final stage = stageCheckpoint(revision, before);
    if (stage == null) throw const ContentBlocked('阶段汇总已超出可查阅范围');
    if (!stage.current) throw const FormatException('阶段或其所用前文需要重审，请重新选择接续材料');
    if (!_stageInputsAllowed(revision)) {
      throw const ContentBlocked('所用前文的阅读权限已变化');
    }
  }

  bool _stageInputsAllowed(String revision) {
    final checkpoint = _stagesByRevision[revision]?.checkpoint;
    if (checkpoint == null ||
        checkpoint.inputs == null && checkpoint.links == null) {
      return true;
    }
    final vault = books.store.vault;
    final stamp = (
      books.downloadGuard.lease(),
      books.chapterPolicy.displayRevision,
      vault.isPrivate(book.id) ? vault.captureSession() : null,
    );
    if (_stageAccessStamp != stamp) {
      _stageAccessStamp = stamp;
      _stageContextAccess.clear();
    }
    final unresolved = <String>[];
    var cursor = revision;
    var allowed = true;
    while (true) {
      if (_stageContextAccess[cursor] case final cached?) {
        allowed = cached;
        break;
      }
      unresolved.add(cursor);
      final item = _stagesByRevision[cursor]!;
      if (!_stageReferencesAllowed(item)) {
        allowed = false;
        break;
      }
      final previous = item.checkpoint.inputs?.stage;
      if (previous == null) break;
      cursor = previous;
    }
    for (final item in unresolved) {
      _stageContextAccess[item] = allowed;
    }
    return allowed;
  }

  bool _stageReferencesAllowed(BookWorkStageCheckpointRef item) {
    final stage = item.checkpoint;
    final inputs = stage.inputs;
    if (inputs != null &&
        (!inputs.chapters.every(
              (input) =>
                  _stageChapterAllowed(_stageSources[input.chapter]!.chapter),
            ) ||
            !inputs.facts.every(
              (use) => _visibleStageFact(use, chapters.length + 1) != null,
            ))) {
      return false;
    }
    for (final use
        in stage.links?.chapters ?? const <BookWorkStageChapterUse>[]) {
      if (!_stageChapterAllowed(_stageSources[use.member.chapter]!.chapter)) {
        return false;
      }
    }
    final members = stage.members.map(
      (member) => _stageSources[member.chapter]!,
    );
    return members.every(
      (source) =>
          visibleStageSummary(source.chapter, stage.review.title) != null &&
          visibleStageSummary(source.chapter, stage.review.summary) != null,
    );
  }

  Future<BookWorkStageMaterial> readStageCheckpoint(
    String revision,
    int before,
    CancellationToken token, {
    bool reviewOriginal = false,
  }) async {
    token.check();
    final stage = stageCheckpoint(revision, before);
    if (stage == null) throw const ContentBlocked('阶段汇总已超出可查阅范围');
    if (!stage.current && reviewOriginal) {
      final original = await _stageOriginalEdition(stage, token);
      return original.readStageCheckpoint(revision, before, token);
    }
    requireStageContinuation(revision, before);
    return _readCurrentStage(stage, before, token);
  }

  Future<BookWorkStageMaterial> _readCurrentStage(
    BookWorkStageView stage,
    int before,
    CancellationToken token,
  ) async {
    final vault = books.store.vault;
    final private = vault.isPrivate(book.id);
    final session = private ? vault.captureSession() : null;
    final lease = books.downloadGuard.lease();
    final display = books.chapterPolicy.displayRevision;
    final cleanup = books.readingCleanup.revision;
    for (final number in stage.chapters) {
      final text = await read(chapters[number - 1], token);
      if (text.stageSummary == null) {
        throw const ContentBlocked('阶段所用的正文或摘要已无法核对');
      }
    }
    for (final use
        in _stagesByRevision[stage.revision]!.checkpoint.links?.chapters ??
            const <BookWorkStageChapterUse>[]) {
      final number = _stageSources[use.member.chapter]!.number;
      final retained = await _readAdoptedChange(number, token);
      if (retained?.revision != use.member.revision) {
        throw const ContentBlocked('沿用的章节已无法核对');
      }
    }
    token.check();
    if (session != null) vault.checkSession(session);
    if (private != vault.isPrivate(book.id) ||
        lease != books.downloadGuard.lease() ||
        display != books.chapterPolicy.displayRevision ||
        cleanup != books.readingCleanup.revision) {
      throw const ContentBlocked('阶段的阅读权限或显示规则已变化');
    }
    requireStageContinuation(stage.revision, before);
    final review = _stagesByRevision[stage.revision]!.checkpoint.review;
    return (
      revision: stage.revision,
      version: stage.version,
      title: review.title,
      summary: review.summary,
      pending: review.pending,
      chapters: stage.chapters,
    );
  }

  Future<BookWorkReading> _stageOriginalEdition(
    BookWorkStageView stage,
    CancellationToken token,
  ) async {
    if (_openArchivedStageEdition case final open?) return open(stage.version);
    final edition = live;
    if (edition == null) throw const FormatException('该阶段的版本暂不可用');
    final variants = BookChapterVariants(
      books,
      book,
      chapters[stage.chapters.last - 1],
      stillAllowed: () => allowed,
    );
    final source = await variants.openWorkVersion(
      edition.branch,
      stage.revision,
      token,
    );
    return BookWorkReading.fromWork(
      variants: variants,
      branch: source.branch,
      revision: source.revision,
      edition: source.edition,
    );
  }
}

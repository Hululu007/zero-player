part of 'book_chapter_variants.dart';

typedef BookWorkStageChange = ({
  BookChapter chapter,
  VersionAnchor anchor,
  String draft,
  String? summary,
  List<String> pendingChecks,
});
typedef _WorkStageAdoption = ({
  BookWorkStageReview? review,
  List<BookWorkStageMember> members,
  BookWorkStageInputs? inputs,
  BookWorkStageLinks? links,
});

extension BookWorkStageAdoption on BookChapterVariants {
  BookWorkStageCheckpoint? _stageForWorkChange(
    _WorkStageAdoption? stage,
    String revision,
  ) {
    stage?.members.add((chapter: chapter.id, revision: revision));
    return switch (stage) {
      (
        review: final BookWorkStageReview review,
        :final members,
        :final inputs,
        :final links,
      ) =>
        BookWorkStageCheckpoint(review, members, inputs: inputs, links: links),
      _ => null,
    };
  }

  void _checkWorkStageText(BookChapter chapter, BookWorkStageReview review) {
    if (!books.policy.textAllowed(review.title) ||
        !books.policy.textAllowed(review.summary)) {
      throw const ContentBlocked('阶段汇总受内容规则限制');
    }
    books.chapterPolicy.checkPrepared(book, chapter, review.title);
    books.chapterPolicy.checkPrepared(book, chapter, review.summary);
  }

  /// Stage chapters share one commit. Each chapter remains an inspectable
  /// revision in the branch's existing history format.
  Future<BookWorkBranch> adoptWorkStage({
    required BookWorkBranch expected,
    required List<BookWorkStageChange> chapters,
    required Future<void> Function() revalidate,
    required CancellationToken token,
    String? sourceEdition,
    String? forkName,
    BookWorkStageReview? review,
    BookWorkStageInputs? inputs,
    BookWorkStageLinks? links,
    Future<void> Function(BookWorkBranch, void Function())? onAdopted,
  }) {
    final selected = List<BookWorkStageChange>.unmodifiable(chapters);
    return _commitDraft(token, (require) async {
      final before = await _workIndex();
      var head = _requireWorkBranch(before, expected.id);
      const stale = FormatException('分支版本已变化，阶段稿需要重新核对');
      if (head != expected ||
          forkName == null && head.state != BookWorkBranchState.active ||
          head.head == null) {
        throw stale;
      }
      if (selected.isEmpty ||
          selected.map((item) => item.chapter.id).toSet().length !=
              selected.length ||
          (inputs != null || links != null) && review == null ||
          review != null && selected.any((item) => item.summary == null)) {
        throw const FormatException('请选择有效的阶段稿章节');
      }
      final basis = sourceEdition ?? head.head!;
      if (forkName == null && basis != head.head) {
        throw const FormatException('旧阶段稿须从原版本另存分支');
      }
      final number = (await _workChange(before, head, basis)).number;
      if (number + selected.length > BookWorkBranches._historyLimit) {
        throw const FormatException('阶段稿超过分支的可保存版本数量');
      }
      await revalidate();
      require();
      final index = await _workIndex();
      head = _requireWorkBranch(index, expected.id);
      if (head != expected) throw stale;
      final pinned = await _stageAdoptionBasis(
        index,
        head,
        basis,
        selected,
        inputs,
        links,
        require,
      );
      final members = <BookWorkStageMember>[];
      // Each chapter appears once, so earlier writes in the batch only change
      // the parent of the next revision. Its source chapter stays pinned.
      for (final (position, item) in selected.indexed) {
        final variants = BookChapterVariants(
          books,
          book,
          item.chapter,
          stillAllowed: stillAllowed,
        );
        final destination = head;
        final parent = position == 0
            ? (id: basis, number: pinned.revision.number)
            : (id: destination.head!, number: destination.count);
        head = await variants._withBranchAccess(
          token,
          (check) => variants._writeWorkDraft(
            index,
            destination,
            pinned,
            parent: parent,
            anchor: item.anchor,
            draft: item.draft,
            stageSummary: item.summary,
            stage: review == null
                ? null
                : (
                    review: position == selected.length - 1 ? review : null,
                    members: members,
                    inputs: inputs,
                    links: links,
                  ),
            token: token,
            require: check,
            forkName: position == 0 ? forkName : null,
            facts: BookWorkDraftFactChanges(stageReviews: item.pendingChecks),
          ),
        );
        require();
      }
      if (onAdopted != null) await onAdopted(head, require);
      books.store.db.beforeCommit(require);
      return head;
    });
  }

  Future<_WorkDraftEdition> _stageAdoptionBasis(
    Map<String, BookWorkBranch> index,
    BookWorkBranch head,
    String basis,
    List<BookWorkStageChange> selected,
    BookWorkStageInputs? inputs,
    BookWorkStageLinks? links,
    void Function() require,
  ) async {
    final prior = inputs?.stage == null && links?.repairs == null
        ? null
        : <BookWorkStageCheckpointRef>[];
    final pinned = await _loadWorkDraftEdition(
      index,
      head,
      basis,
      require,
      checkpoints: prior,
    );
    if (inputs != null) {
      await _checkStageInputs(pinned, selected, inputs, prior, require);
    }
    if (links != null) _checkStageLinks(pinned, selected, links, prior);
    return pinned;
  }

  void _checkStageLinks(
    _WorkDraftEdition pinned,
    List<BookWorkStageChange> selected,
    BookWorkStageLinks links,
    List<BookWorkStageCheckpointRef>? prior,
  ) {
    const invalid = FormatException('本阶段的重写来源或沿用章节已变化');
    final positions = {
      for (final (number, chapter) in pinned.catalog.indexed)
        chapter.id: number,
    };
    final numbers = [
      for (final item in selected) positions[item.chapter.id] ?? -1,
    ];
    if (numbers.contains(-1) ||
        !links.precedeTargets(numbers, (id) => positions[id])) {
      throw invalid;
    }
    for (final use in links.chapters) {
      final change = pinned.changes[use.member.chapter];
      if (change?.revision != use.member.revision ||
          change?.baseOnly != false) {
        throw invalid;
      }
    }
    if (links.repairs case final revision?) {
      final source = prior
          ?.where((item) => item.revision == revision)
          .firstOrNull;
      if (source == null ||
          !source.checkpoint.includesPinnedChapters(
            selected.map((item) => item.chapter.id),
            (id) => pinned.changes[id]?.revision,
          )) {
        throw invalid;
      }
    }
  }

  Future<void> _checkStageInputs(
    _WorkDraftEdition pinned,
    List<BookWorkStageChange> selected,
    BookWorkStageInputs inputs,
    List<BookWorkStageCheckpointRef>? prior,
    void Function() require,
  ) async {
    final positions = {
      for (final (number, item) in pinned.catalog.indexed) item.id: number,
    };
    final first = selected
        .map((item) => positions[item.chapter.id] ?? -1)
        .reduce(min);
    bool precedes(BookWorkStageMember member) {
      final position = positions[member.chapter];
      final change = pinned.changes[member.chapter];
      return position != null &&
          position < first &&
          change?.revision == member.revision &&
          change?.baseOnly == false;
    }

    const invalid = FormatException('阶段接续材料与采用前版本不符');
    if (!inputs.chapters.every(precedes)) throw invalid;
    if (inputs.stage case final revision?) {
      final source = prior
          ?.where((item) => item.revision == revision)
          .firstOrNull;
      if (source == null || !source.checkpoint.members.every(precedes)) {
        throw invalid;
      }
    }
    if (inputs.facts.isNotEmpty) {
      await _checkStageFactInputs(
        pinned,
        selected,
        inputs.facts,
        positions,
        require,
      );
    }
  }
}

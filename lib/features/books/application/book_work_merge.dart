part of 'book_chapter_variants.dart';

typedef BookWorkMergeItem = ({
  BookWorkChapter incoming,
  BookWorkChapter? current,
  bool conflict,
  bool storyOnly,
  String? blockedReason,
});

typedef BookWorkTimelineItem = ({
  BookWorkRevision revision,
  String? mergedFrom,
  bool storyOnly,
  String? summary,
});

// Chapter selections retain their identities across both forks and selective
// merges. A shared selection is the common base for that chapter alone.
typedef _SelectionKey = (String, String, String, String?, bool);

_SelectionKey _selectionKey(_WorkChange change) => (
  change.chapter,
  change.branch,
  change.revision,
  change.story,
  change.baseOnly,
);

typedef _WorkMergePlan = ({
  List<BookWorkMergeItem> items,
  Map<String, _WorkChange> incoming,
  List<BookChapter> catalog,
  Map<String, String> proofs,
});

extension BookWorkMerge on BookChapterVariants {
  Future<List<BookWorkMergeItem>> previewWorkMerge({
    required BookWorkBranch source,
    required BookWorkBranch target,
    required CancellationToken token,
  }) => _withBranchAccess(token, (require) async {
    final index = await _workIndex();
    final plan = await _workMergePlan(index, source, target, token, require);
    return plan.items;
  }, readOnly: true);

  Future<_WorkMergePlan> _workMergePlan(
    Map<String, BookWorkBranch> index,
    BookWorkBranch source,
    BookWorkBranch target,
    CancellationToken token,
    void Function() require,
  ) async {
    if (_requireWorkBranch(index, source.id) != source ||
        _requireWorkBranch(index, target.id) != target ||
        source.head == null ||
        source.id == target.id ||
        target.state != BookWorkBranchState.active) {
      throw const FormatException('分支已变化，请重新选择合并的分支');
    }
    final sourceHead = (await _lastWorkChange(index, source))!;
    final targetHead = await _lastWorkChange(index, target);
    final origin = await _readWorkCatalog(sourceHead.catalog);
    final sourceCatalog = origin?.chapters ?? await _currentWorkCatalog();
    final base = targetHead == null
        ? origin
        : await _readWorkCatalog(targetHead.catalog);
    final catalog = base?.chapters ?? await _currentWorkCatalog();
    final proofs = base?.proofs ?? await _workProofs(catalog, require);
    final sourceHistory = <_SelectionKey>{};
    final targetHistory = <_SelectionKey>{};
    final incoming = await _workSelections(
      index,
      source,
      source.head!,
      require,
      visit: (change) => sourceHistory.add(_selectionKey(change)),
    );
    final current = target.head == null
        ? const <String, _WorkChange>{}
        : await _workSelections(
            index,
            target,
            target.head!,
            require,
            visit: (change) => targetHistory.add(_selectionKey(change)),
          );
    final targets = {for (final chapter in catalog) chapter.id: chapter};
    if (!sourceCatalog.map((c) => c.id).toSet().containsAll(incoming.keys) ||
        !current.keys.every(targets.containsKey)) {
      throw const FormatException('目录缺少分支引用的章节');
    }
    final items = <BookWorkMergeItem>[];
    var sameOrder = true;
    for (final (number, item) in sourceCatalog.indexed) {
      sameOrder =
          sameOrder && number < catalog.length && catalog[number].id == item.id;
      final next = incoming[item.id];
      // Follow effective ancestry only. An explicit rollback discards the
      // superseded path, so a later re-merge is possible.
      if (next == null || targetHistory.contains(_selectionKey(next))) continue;
      require();
      books.requireBook(book, item);
      final previous = current[item.id];
      final destination = targets[item.id];
      if (destination != null) books.requireBook(book, destination);
      final originalProof = origin?.proofs[item.id];
      final targetProof = proofs[item.id];
      String? blocked;
      if (!sameOrder ||
          destination == null ||
          destination.uri != item.uri ||
          destination.title != item.title) {
        blocked = '两条分支的目录不一致，无法核对这一章';
      } else if (originalProof != null &&
          targetProof != null &&
          originalProof != targetProof) {
        blocked = '这一章的底本版本不同';
      } else if (previous != null &&
          previous.story != null &&
          previous.story != next.story) {
        blocked = await _lockedStoryReason(previous, next, token);
      }
      items.add((
        incoming: (chapter: item, branch: next.branch, revision: next.revision),
        current: previous == null
            ? null
            : (
                chapter: destination!,
                branch: previous.branch,
                revision: previous.revision,
              ),
        conflict:
            previous != null &&
            !sourceHistory.contains(_selectionKey(previous)),
        storyOnly: previous == null
            ? next.baseOnly
            : previous.revision == next.revision,
        blockedReason: blocked,
      ));
    }
    return (
      items: List<BookWorkMergeItem>.unmodifiable(items),
      incoming: incoming,
      catalog: catalog,
      proofs: proofs,
    );
  }

  Future<String?> _lockedStoryReason(
    _WorkChange current,
    _WorkChange next,
    CancellationToken token,
  ) async {
    final pins = await _readStoryPinReferences(current, token);
    final incoming = next.story == null
        ? const <String, String>{}
        : await _readStoryPinReferences(next, token);
    final key = _storyKey(current.branch, chapterId: current.chapter);
    for (final pin in pins.entries) {
      token.check();
      if (incoming[pin.key] == pin.value) continue;
      final entry = await _loadStoryRevision(key, pin.key, pin.value);
      if (!books.policy.textAllowed(entry.searchable)) return '当前设定不可读';
      if (entry.locked) return '目标分支有锁定的设定，请先解锁';
    }
    return null;
  }

  /// Rechecks both heads, chapter identities, frozen source proofs and notes
  /// inside one transaction. No network read or model call is involved.
  Future<BookWorkBranch> mergeWorkBranches({
    required BookWorkBranch source,
    required BookWorkBranch target,
    required Set<String> chapterIds,
    required CancellationToken token,
  }) {
    final chosen = Set<String>.of(chapterIds);
    return _withBranchAccess(token, (require) async {
      final index = await _workIndex();
      final plan = await _workMergePlan(index, source, target, token, require);
      final selected = plan.items
          .where((item) => chosen.contains(item.incoming.chapter.id))
          .toList();
      if (chosen.isEmpty || chosen.length != selected.length) {
        throw const FormatException('请选择可合并的章节');
      }
      if (target.count + chosen.length > BookWorkBranches._historyLimit) {
        throw const FormatException('合并后将超出分支版本上限，请减少所选章节');
      }
      final checkSource = _checkWorkLabel(source.name, require);
      final check = _checkWorkLabel(target.name, checkSource);
      final proofs = Map.of(plan.proofs);
      for (final item in selected) {
        check();
        if (item.blockedReason case final reason?) {
          throw FormatException(reason);
        }
        final incoming = item.incoming;
        final scope = BookChapterVariants(
          books,
          book,
          incoming.chapter,
          stillAllowed: stillAllowed,
        );
        final id = incoming.chapter.id;
        final text = await scope._readRevision(
          check,
          incoming.branch,
          incoming.revision,
          token,
          requireStageSummaryAccess: true,
        );
        if (proofs.putIfAbsent(id, () => text.proofFingerprint) !=
            text.proofFingerprint) {
          throw FormatException('「${incoming.chapter.title}」的底本版本不同');
        }
        if (item.current case final current?) {
          final previous = await readWorkChapter(current, token);
          if (previous.proofFingerprint != text.proofFingerprint ||
              previous.original != text.original) {
            throw const FormatException('两条分支的底本不一致，无法合并');
          }
        }
        final next = plan.incoming[id]!;
        if (next.story != null) {
          final entries = await scope._readPinnedStory(
            next,
            token,
            requireAll: true,
          );
          if (entries.any(
            (entry) =>
                (entry.activeChapters?.first ?? 0) > plan.catalog.length ||
                (entry.activeChapters?.last ?? 0) > plan.catalog.length ||
                (entry.retiredFrom ?? 0) > plan.catalog.length,
          )) {
            throw const FormatException('合并的设定超出了目标分支的目录范围');
          }
        }
      }
      final catalog = await _writeWorkCatalog(plan.catalog, proofs, check);
      var result = target;
      for (final item in selected) {
        final change = plan.incoming[item.incoming.chapter.id]!;
        result = await _appendWorkChange(index, result.id, result.name, (
          parent: result.head,
          number: result.count + 1,
          chapter: change.chapter,
          branch: change.branch,
          revision: change.revision,
          story: change.story,
          catalog: catalog,
          restoredFrom: null,
          baseOnly: change.baseOnly,
          // A stage checkpoint belongs to the complete source history.
          stage: null,
        ), check);
        await books.store.writeBookValue(book, _mergeOriginKey(result.head!), [
          source.id,
          source.head,
          versionTextDigest(jsonEncode([result.head, source.id, source.head])),
        ]);
      }
      check();
      await _saveWorkIndex(index);
      return result;
    });
  }

  String _mergeOriginKey(String id) => '$_workPrefix:merge:$id';

  /// Load at most one page of excerpts. An inaccessible historical text
  /// removes only its excerpt, preserving the same navigation as workHistory.
  Future<List<BookWorkTimelineItem>> workTimeline(
    String branchId,
    CancellationToken token, {
    String? before,
  }) => _withBranchAccess(token, (require) async {
    final index = await _workIndex();
    final branch = _requireWorkBranch(index, branchId);
    final page = await _workHistoryPage(index, branch, before, require);
    final origins = await books.store.readWorkStoryRecords(
      book,
      page.keys.map(_mergeOriginKey),
      require,
    );
    final cache = Map.of(page);
    final result = <BookWorkTimelineItem>[];
    String? lastCatalog;
    Map<String, (int, BookChapter)>? chapters;
    for (final row in page.entries) {
      require();
      final change = row.value;
      final origin = origins[_mergeOriginKey(row.key)];
      String? source;
      if (origin case [
        final String id,
        final String head,
        final String digest,
      ] when versionTextDigest(jsonEncode([row.key, id, head])) == digest) {
        final merged = index[id];
        source =
            merged != null &&
                merged.state != BookWorkBranchState.removed &&
                books.policy.textAllowed(merged.name)
            ? merged.name
            : '其他分支';
      }
      var storyOnly = false;
      String? summary;
      if (change.restoredFrom == null) {
        final previous = await _timelinePrevious(
          index,
          branch,
          cache,
          change,
          require,
        );
        final sameRevision = previous?.revision == change.revision;
        storyOnly = previous == null
            ? change.baseOnly
            : sameRevision && previous.story != change.story;
        if (sameRevision && !storyOnly && previous?.catalog != change.catalog) {
          summary = '补齐了已缓存的章节';
        } else if (storyOnly || !sameRevision) {
          try {
            if (chapters == null || lastCatalog != change.catalog) {
              final base = await _readWorkCatalog(change.catalog);
              final catalog = base?.chapters ?? await _currentWorkCatalog();
              chapters = {
                for (final entry in catalog.indexed) entry.$2.id: entry,
              };
              lastCatalog = change.catalog;
            }
            if (chapters[change.chapter] case (final offset, final item)) {
              final scope = BookChapterVariants(
                books,
                book,
                item,
                stillAllowed: stillAllowed,
              );
              summary = await scope._timelineExcerpt(
                change,
                previous,
                token,
                require,
                storyChapter: storyOnly ? offset + 1 : null,
              );
            }
          } on FormatException {
            require();
          }
        }
      }
      result.add((
        revision: _revisionOf(row.key, change),
        mergedFrom: source,
        storyOnly: storyOnly,
        summary: summary,
      ));
    }
    return result;
  }, readOnly: true);

  /// Find the prior selection for the same chapter, following rollbacks even
  /// when the previous version lies on an older page. Cache metadata only.
  Future<_WorkChange?> _timelinePrevious(
    Map<String, BookWorkBranch> index,
    BookWorkBranch branch,
    Map<String, _WorkChange> cache,
    _WorkChange change,
    void Function() require,
  ) async {
    var cursor = change.parent;
    var ceiling = change.number;
    var restored = false;
    while (cursor != null) {
      if (!cache.containsKey(cursor)) {
        require();
        final batch = await books.store.readWorkSelectionHistory(
          book,
          cursor,
          require,
        );
        for (final row in batch) {
          cache[row.revision] = _decodeWorkChange(
            index,
            branch,
            row.revision,
            row.value,
          );
        }
      }
      final previous = cache[cursor];
      if (previous == null ||
          previous.number >= ceiling ||
          !restored && previous.number != ceiling - 1) {
        throw BookWorkBranches._invalidWork;
      }
      restored = previous.restoredFrom != null;
      if (!restored && previous.chapter == change.chapter) return previous;
      ceiling = previous.number;
      cursor = previous.restoredFrom ?? previous.parent;
    }
    return null;
  }

  Future<String?> _timelineExcerpt(
    _WorkChange change,
    _WorkChange? previous,
    CancellationToken token,
    void Function() require, {
    required int? storyChapter,
  }) async {
    books.requireBook(book, chapter);
    final text = await _readRevision(
      require,
      change.branch,
      change.revision,
      token,
    );
    if (storyChapter != null) {
      if (change.story == null) return null;
      final pins = await _readStoryPinReferences(change, token);
      final old = previous == null || previous.story == null
          ? const <String, String>{}
          : await _readStoryPinReferences(previous, token);
      final pin = pins.entries.where((p) => p.value != old[p.key]).firstOrNull;
      if (pin == null) return null;
      final entry = await _loadStoryRevision(
        _storyKey(change.branch),
        pin.key,
        pin.value,
      );
      if (!entry.visibleThrough(storyChapter) ||
          !books.policy.textAllowed(entry.searchable)) {
        return null;
      }
      if (entry.draftEvidence case final evidence?
          when entry.revision == change.revision) {
        readStoryTextEvidence(evidence, text.modified);
      }
      final label = [
        if (entry.locked) '已锁定',
        entry.displayTitle,
        entry.content,
      ].join(' · ');
      final summary = bookLabel(String.fromCharCodes(label.runes.take(72)));
      _checkBookText(summary);
      return books.policy.textAllowed(summary) ? summary : null;
    }
    final before = previous == null
        ? text.original
        : (await _readRevision(
            require,
            previous.branch,
            previous.revision,
            token,
          )).modified;
    final after = text.modified;
    if (before == after) return null;
    var first = 0;
    while (first < before.length &&
        first < after.length &&
        before.codeUnitAt(first) == after.codeUnitAt(first)) {
      first++;
    }
    String excerpt(String body) {
      var start = max(0, first - 8);
      var end = min(body.length, first + 32);
      if (!versionTextBoundary(body, start)) start--;
      if (!versionTextBoundary(body, end)) end--;
      return '${start == 0 ? '' : '…'}${bookLabel(body.substring(start, end))}'
          '${end == body.length ? '' : '…'}';
    }

    final summary = '${excerpt(before)} → ${excerpt(after)}';
    _checkBookText(summary);
    return books.policy.textAllowed(summary) ? summary : null;
  }
}

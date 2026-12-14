part of 'book_chapter_version_dialog.dart';

bool _draftFactHasConflict(BookStoryReview review) =>
    review.conflicting || review.identityNeedsReview;

final class _WorkDraftFactsDialog extends StatefulWidget {
  const _WorkDraftFactsDialog(
    this.scope,
    this.initial,
    this.allowed,
    this.accessChanges,
  );

  final BookWorkDraftFacts scope;
  final BookWorkDraftFactChanges initial;
  final bool Function() allowed;
  final Listenable accessChanges;

  @override
  State<_WorkDraftFactsDialog> createState() => _WorkDraftFactsState();
}

final class _WorkDraftFactsState extends State<_WorkDraftFactsDialog> {
  late final _added = [...widget.initial.added];
  late final _retired = {...widget.initial.retired};

  BookWorkDraftFactChanges get _changes => BookWorkDraftFactChanges(
    added: List.unmodifiable(_added),
    retired: Map.unmodifiable(_retired),
    catalogDigest: widget.scope.catalogDigest,
  );

  Future<void> _edit([int? position]) async {
    final result = await showBookStoryEditor(
      context,
      kind: BookStoryEntryKind.fact,
      revision: '',
      existing: position == null ? null : _added[position],
      chapterLimit: widget.scope.chapterCount,
      allowed: widget.allowed,
      accessChanges: widget.accessChanges,
    );
    if (!mounted || result == null || !widget.allowed()) return;
    setState(() {
      if (position == null) {
        _added.add(result);
      } else {
        _added[position] = result;
      }
    });
  }

  Widget _queuedFact(int index, BookStoryReview review) {
    final entry = _added[index];
    return ListTile(
      onTap: () => _edit(index),
      title: Text(entry.displayTitle),
      subtitle: Text(
        [
          if (entry.perspective.isNotEmpty) entry.perspective,
          _storyChapterWindowLabel(
            entry.activeChapters ??
                (first: widget.scope.chapterNumber, last: null),
          ),
          if (_draftFactHasConflict(review)) review.label,
          entry.content,
        ].join(' · '),
      ),
      trailing: IconButton(
        tooltip: '移除新增设定',
        onPressed: () => setState(() => _added.removeAt(index)),
        icon: const Icon(Icons.close),
      ),
    );
  }

  Widget _retirement(BookStoryEntry entry) => CheckboxListTile(
    title: Text(entry.displayTitle),
    subtitle: Text(
      [
        if (entry.perspective.isNotEmpty) entry.perspective,
        entry.content,
        if (entry.locked) '已锁定，可在设定页解锁',
      ].join(' · '),
    ),
    value: _retired.containsKey(entry.id),
    onChanged: entry.locked
        ? null
        : (selected) => setState(() {
            if (selected == true) {
              _retired[entry.id] = entry.digest;
            } else {
              _retired.remove(entry.id);
            }
          }),
  );

  @override
  Widget build(BuildContext context) {
    final reviews = widget.scope.review(_changes);
    final current = widget.scope.current.toList();
    return AlertDialog(
      title: const Text('试写设定变更'),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('新增和废止随试写一起采用。默认从第 ${widget.scope.chapterNumber} 章生效。'),
            for (final (index, review) in reviews.indexed)
              _queuedFact(index, review),
            TextButton.icon(
              onPressed: _edit,
              icon: const Icon(Icons.add),
              label: const Text('添加设定'),
            ),
            if (current.isNotEmpty)
              ExpansionTile(
                title: const Text('废止本章设定'),
                subtitle: _retired.isEmpty
                    ? null
                    : Text('已选 ${_retired.length} 条'),
                tilePadding: EdgeInsets.zero,
                children: [
                  SizedBox(
                    height: (MediaQuery.sizeOf(context).height * .3).clamp(
                      105,
                      240,
                    ),
                    child: ListView.builder(
                      itemCount: current.length,
                      itemBuilder: (_, index) => _retirement(current[index]),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _changes),
          child: const Text('完成核对'),
        ),
      ],
    );
  }
}

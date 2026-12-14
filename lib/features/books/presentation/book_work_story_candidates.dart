part of 'book_chapter_version_dialog.dart';

Future<bool?> chooseWorkStoryCandidateProcessor(
  BuildContext context, {
  required bool Function() allowed,
  required Listenable accessChanges,
}) => showDialog<bool>(
  context: context,
  builder: (dialog) => _versionAccess(
    allowed,
    accessChanges,
    SimpleDialog(
      title: const Text('提取候选设定'),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog, true),
          child: const Text('本机提取'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog, false),
          child: const Text('使用已配置模型'),
        ),
      ],
    ),
  ),
);

Future<List<BookWorkStoryFact>?> showWorkStoryCandidateReview(
  BuildContext context, {
  required List<BookStoryCandidate> candidates,
  required List<BookWorkStoryNote> notes,
  required int chapterNumber,
  required int chapterCount,
  required bool Function() allowed,
  required Listenable accessChanges,
}) => showDialog<List<BookWorkStoryFact>>(
  context: context,
  builder: (_) => _versionAccess(
    allowed,
    accessChanges,
    _WorkStoryCandidateDialog(
      candidates,
      notes,
      chapterNumber,
      chapterCount,
      allowed,
      accessChanges,
    ),
  ),
);

final class _WorkStoryCandidateDialog extends StatefulWidget {
  const _WorkStoryCandidateDialog(
    this.candidates,
    this.notes,
    this.chapterNumber,
    this.chapterCount,
    this.allowed,
    this.accessChanges,
  );

  final List<BookStoryCandidate> candidates;
  final List<BookWorkStoryNote> notes;
  final int chapterNumber, chapterCount;
  final bool Function() allowed;
  final Listenable accessChanges;

  @override
  State<_WorkStoryCandidateDialog> createState() => _WorkStoryCandidateState();
}

final class _WorkStoryCandidateState extends State<_WorkStoryCandidateDialog> {
  late final _drafts = [
    for (final candidate in widget.candidates)
      candidate.entry.identify(
        '',
        '',
        activeChapters: (first: widget.chapterNumber, last: null),
      ),
  ];
  final _selected = <int>{};

  Future<void> _edit(int index) async {
    final updated = await showDialog<BookStoryEntry>(
      context: context,
      builder: (_) => _versionAccess(
        widget.allowed,
        widget.accessChanges,
        _StoryEditor(
          BookStoryEntryKind.fact,
          _drafts[index],
          '',
          chapterLimit: widget.chapterCount,
          dependencyOptions: widget.notes,
        ),
      ),
    );
    if (mounted && updated != null && widget.allowed()) {
      setState(() => _drafts[index] = updated);
    }
  }

  void _accept() {
    if (!widget.allowed()) return;
    Navigator.pop(
      context,
      List<BookWorkStoryFact>.unmodifiable([
        for (final (index, entry) in _drafts.indexed)
          if (_selected.contains(index))
            (entry: entry, evidence: widget.candidates[index].evidence),
      ]),
    );
  }

  Widget _candidate(int index) {
    final entry = _drafts[index];
    final locked = widget.notes.any(
      (note) => note.entry.locked && storyFactsConflict(entry, note.entry),
    );
    final conflicts =
        locked ||
        widget.notes.any((note) => storyFactsConflict(entry, note.entry));
    final otherCandidate = _selected.any(
      (other) =>
          other != index &&
          storyFactsConflict(entry, _drafts[other].identify('$other', '')),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: CheckboxListTile(
            title: Text(entry.displayTitle),
            subtitle: Text(
              [
                entry.content,
                entry.perspective.isEmpty ? '叙述事实' : '知情人 ${entry.perspective}',
                if (entry.activeChapters case final range?)
                  storyChapterWindowLabel(BookStoryEntryKind.fact, range),
                widget.candidates[index].evidence.quote,
                if (locked) '与锁定设定可能冲突' else if (conflicts) '与范围内设定可能冲突',
                if (otherCandidate) '与另一所选候选可能冲突',
                if (entry.checked) '已核对',
              ].join('\n'),
            ),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _selected.contains(index),
            onChanged: (selected) => setState(() {
              if (selected == true) {
                _selected.add(index);
              } else {
                _selected.remove(index);
              }
            }),
          ),
        ),
        IconButton(
          tooltip: '编辑候选设定',
          icon: const Icon(Icons.edit_outlined),
          onPressed: () => _edit(index),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('核对候选设定'),
    scrollable: true,
    content: SizedBox(
      width: 540,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_drafts.isEmpty) const Text('此选区暂无有出处的候选设定。'),
          for (final (index, _) in _drafts.indexed) _candidate(index),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      if (_drafts.isNotEmpty)
        FilledButton(
          onPressed: _selected.isEmpty ? null : _accept,
          child: Text('保存所选设定（${_selected.length}）'),
        ),
    ],
  );
}

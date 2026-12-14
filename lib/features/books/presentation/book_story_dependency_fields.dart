part of 'book_chapter_version_dialog.dart';

extension _StoryDependencyFields on _StoryEditorState {
  Widget _dependencyFields() {
    final available = widget.dependencyOptions
        .where(
          (note) =>
              note.entry.kind == BookStoryEntryKind.fact &&
              note.entry.id != widget.entry?.id,
        )
        .toList(growable: false);
    final hidden = _dependencies.keys.toSet().difference(
      available.map((note) => note.entry.id).toSet(),
    );
    final matching = available
        .where(
          (note) => _dependencyQuery.matches(
            note.entry,
            chapterTitle: note.chapter.title,
          ),
        )
        .toList(growable: false);
    return ExpansionTile(
      title: const Text('依赖设定'),
      subtitle: _dependencies.isEmpty
          ? null
          : Text('已选 ${_dependencies.length} 条'),
      children: [
        if (hidden.isNotEmpty)
          TextButton(
            onPressed: !_editable
                ? null
                : () => _changeDependencies(() {
                    _dependencies.removeWhere((id, _) => hidden.contains(id));
                  }),
            child: Text('移除范围外的 ${hidden.length} 条引用'),
          ),
        if (available.isNotEmpty) ...[
          TextField(
            decoration: const InputDecoration(labelText: '查找已选范围内的设定'),
            onChanged: _findDependency,
          ),
          SizedBox(
            height: 144,
            child: ListView.builder(
              itemCount: matching.length,
              itemBuilder: (_, index) => _dependencyChoice(matching[index]),
            ),
          ),
        ] else
          const Text('当前范围内没有可选设定'),
      ],
    );
  }

  Widget _dependencyChoice(BookWorkStoryNote note) {
    final entry = note.entry;
    final stored = _dependencies[entry.id];
    final selected = stored != null && stored == entry.digest;
    final changed = stored != null && !selected;
    final editable =
        _editable &&
        (stored != null ||
            _dependencies.length < BookStoryEntry.maxDependencies);
    return CheckboxListTile(
      title: Text(entry.displayTitle),
      subtitle: Text(
        [
          note.chapter.title,
          if (entry.perspective.isNotEmpty) '知情人 ${entry.perspective}',
          if (changed) '引用已变化',
          entry.content,
        ].join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      value: selected,
      onChanged: !editable
          ? null
          : (value) => _changeDependencies(() {
              if (value == true) {
                _dependencies[entry.id] = entry.digest;
              } else {
                _dependencies.remove(entry.id);
              }
            }),
    );
  }
}

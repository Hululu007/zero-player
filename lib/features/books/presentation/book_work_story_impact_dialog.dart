part of 'book_chapter_version_dialog.dart';

extension _WorkStoryImpactReview on _WorkStoryState {
  Future<void> _toggleStoryLock(BookWorkStoryNote note) async {
    final entry = note.entry;
    final accepted = await _reviewStoryImpact(
      note,
      action: entry.locked ? '核对影响后解除锁定' : '核对影响后锁定',
    );
    if (!accepted || !mounted) return;
    await _change(
      (editing, token) => editing.variants.lockWorkStoryEntry(
        expected: editing.branch,
        chapterId: note.chapter.id,
        id: entry.id,
        entryDigest: entry.digest,
        locked: !entry.locked,
        token: token,
      ),
    );
  }

  Future<bool> _reviewStoryImpact(
    BookWorkStoryNote source, {
    String? action,
  }) async {
    final index = _index;
    if (!mounted || !widget.allowed() || index == null) return false;
    final links = workStoryImpact(source, index);
    if (action != null && links.isEmpty) return true;
    final range = '第 ${_first.text.trim()}–${_last.text.trim()} 章';
    final prior = widget.editing?.branch.count;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => _versionAccess(
        widget.allowed,
        widget.accessChanges,
        _WorkStoryImpactDialog(
          source: source,
          links: links,
          range: range,
          withoutNotes: index.withoutNotes,
          prior: prior,
          action: action,
        ),
      ),
    );
    return accepted == true && mounted && widget.allowed();
  }
}

final class _WorkStoryImpactDialog extends StatelessWidget {
  const _WorkStoryImpactDialog({
    required this.source,
    required this.links,
    required this.range,
    required this.withoutNotes,
    required this.prior,
    required this.action,
  });

  final BookWorkStoryNote source;
  final List<BookWorkStoryImpact> links;
  final String range;
  final int withoutNotes;
  final int? prior;
  final String? action;

  @override
  Widget build(BuildContext context) {
    final chapters = links.map((link) => link.note.chapter.id).toSet().length;
    return AlertDialog(
      title: Text(action == null ? '受影响章节' : '修改前核对影响'),
      scrollable: true,
      content: SizedBox(
        width: 510,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(source.entry.displayTitle),
            Text('本次核对范围为 $range。范围外章节仍待核对。'),
            if (withoutNotes > 0) Text('$withoutNotes 章暂无设定或提纲记录。'),
            if (links.isEmpty)
              const Text('当前范围没有已记录的下游引用。')
            else ...[
              Text('$chapters 章 · ${links.length} 条引用'),
              SizedBox(
                height: (links.length * 82.0).clamp(
                  82.0,
                  (MediaQuery.sizeOf(context).height * .36).clamp(112.0, 320.0),
                ),
                child: ListView.builder(
                  primary: false,
                  itemCount: links.length,
                  itemBuilder: (_, i) => _impactLink(links[i]),
                ),
              ),
            ],
            if (action != null && prior != null)
              Text('可在分支的版本历史回查或回退到修改前的版本 $prior。'),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(action == null ? '关闭' : '取消修改'),
        ),
        if (action case final label?)
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(label),
          ),
      ],
    );
  }

  Widget _impactLink(BookWorkStoryImpact link) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text('${link.note.chapter.title} · ${link.note.entry.displayTitle}'),
    subtitle: Text(
      '${link.indirect ? '经「${link.via.entry.displayTitle}」间接依赖' : '直接依赖此设定'}'
      ' · ${link.note.review.label}',
    ),
  );
}

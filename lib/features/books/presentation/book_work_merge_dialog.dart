part of 'book_chapter_version_dialog.dart';

typedef _MergeSide = ({String text, List<BookWorkStoryNote> notes});
typedef _MergeComparison = ({
  BookWorkMergeItem item,
  _MergeSide current,
  _MergeSide incoming,
});

final class _WorkMergeDialog extends StatefulWidget {
  const _WorkMergeDialog({
    required this.target,
    required this.sources,
    required this.variants,
    required this.token,
    required this.allowed,
    required this.cancel,
    required this.complete,
  });

  final BookWorkBranch target;
  final List<BookWorkBranch> sources;
  final BookChapterVariants variants;
  final CancellationToken token;
  final bool Function() allowed;
  final VoidCallback cancel;
  final ValueChanged<BookWorkBranch> complete;

  @override
  State<_WorkMergeDialog> createState() => _WorkMergeDialogState();
}

final class _WorkMergeDialogState extends State<_WorkMergeDialog> {
  final _lifetime = CancellationToken();
  BookWorkBranch? _source;
  List<BookWorkMergeItem>? _items;
  _MergeComparison? _comparison;
  // A missing choice for a conflict must be resolved before any chapter moves.
  final _choices = <String, bool>{};
  bool _conflictsOnly = false;
  bool _busy = false;
  bool _saving = false;
  bool _applied = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.sources.length == 1) {
      unawaited(_preview(widget.sources.single));
    }
  }

  @override
  void dispose() {
    _lifetime.cancel();
    super.dispose();
  }

  Future<void> _run(
    Future<void> Function(CancellationToken) operation, {
    bool saving = false,
  }) async {
    if (_busy || !widget.allowed()) return;
    setState(() {
      _busy = true;
      _saving = saving;
      _error = null;
    });
    try {
      await withLinkedCancellation(widget.token, _lifetime, operation);
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) setState(() => _error = error.message);
    } on Exception {
      if (mounted && widget.allowed()) {
        setState(() => _error = '暂时无法核对分支，请稍后重试。');
      }
    } finally {
      if (mounted && !_applied) {
        setState(() {
          _busy = false;
          _saving = false;
        });
      }
    }
  }

  Future<void> _preview(BookWorkBranch source) => _run((token) async {
    final items = await widget.variants.previewWorkMerge(
      source: source,
      target: widget.target,
      token: token,
    );
    if (!mounted || !widget.allowed()) return;
    setState(() {
      _source = source;
      _items = items;
      _conflictsOnly = false;
      _choices.clear();
      for (final item in items) {
        if (item.blockedReason == null && !item.conflict) {
          _choices[item.incoming.chapter.id] = true;
        }
      }
    });
  });

  Future<void> _compare(BookWorkMergeItem item) => _run((token) async {
    final variants = widget.variants;
    final id = item.incoming.chapter.id;
    Future<List<BookWorkStoryNote>> notes(BookWorkBranch branch) async {
      final index = await variants.workStory(
        branch.id,
        branch.head!,
        token,
        firstChapterId: id,
        lastChapterId: id,
      );
      return index.notes;
    }

    final incoming = await variants.readWorkChapter(item.incoming, token);
    final previous = item.current;
    final current = previous == null
        ? null
        : await variants.readWorkChapter(previous, token);
    final _MergeComparison data = (
      item: item,
      current: (
        text: current?.modified ?? incoming.original,
        notes: current == null ? const [] : await notes(widget.target),
      ),
      incoming: (text: incoming.modified, notes: await notes(_source!)),
    );
    if (mounted && widget.allowed()) setState(() => _comparison = data);
  });

  void _choose(BookWorkMergeItem item, bool incoming) {
    setState(() {
      _error = null;
      _choices[item.incoming.chapter.id] = incoming;
      _comparison = null;
    });
  }

  Future<void> _merge(Set<String> ids) => _run((token) async {
    final result = await widget.variants.mergeWorkBranches(
      source: _source!,
      target: widget.target,
      chapterIds: ids,
      token: token,
    );
    if (!mounted || !widget.allowed()) return;
    _applied = true;
    widget.complete(result);
  }, saving: true);

  void _back() {
    if (_saving) return;
    if (_comparison == null) {
      _lifetime.cancel();
      widget.cancel();
    } else {
      setState(() => _comparison = null);
    }
  }

  Widget _sourceList() => ListView.builder(
    itemCount: widget.sources.length + 1,
    itemBuilder: (context, index) {
      if (index == 0) {
        return Text('选择要合入「${widget.target.name}」的来源分支');
      }
      final source = widget.sources[index - 1];
      return ListTile(
        leading: const Icon(Icons.fork_right),
        title: Text(source.name),
        subtitle: Text('版本 ${source.count}'),
        trailing: const Icon(Icons.chevron_right),
        onTap: _busy ? null : () => _preview(source),
      );
    },
  );

  Widget _choiceRow(BookWorkMergeItem item) {
    final id = item.incoming.chapter.id;
    final selected = _choices[id];
    final blocked = item.blockedReason;
    final conflict = item.conflict && blocked == null;
    final colors = Theme.of(context).colorScheme;
    final heading = item.storyOnly ? '仅调整设定' : '章节改写';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Divider(),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: blocked != null
              ? const Icon(Icons.lock_outline)
              : conflict
              ? Icon(Icons.call_split, color: colors.tertiary)
              : Checkbox(
                  value: selected!,
                  onChanged: _busy ? null : (value) => _choose(item, value!),
                ),
          title: Text(item.incoming.chapter.title),
          subtitle: Text(blocked ?? (conflict ? '$heading · 两边都改过' : heading)),
          trailing: blocked != null
              ? null
              : TextButton(
                  onPressed: _busy ? null : () => _compare(item),
                  child: const Text('对照'),
                ),
          onTap: _busy || blocked != null
              ? null
              : conflict
              ? () => _compare(item)
              : () => _choose(item, !selected!),
        ),
        if (conflict)
          Wrap(
            spacing: 8,
            children: [
              for (final incoming in [false, true])
                ChoiceChip(
                  label: Text(incoming ? '采用来源' : '保留当前'),
                  selected: selected == incoming,
                  onSelected: _busy ? null : (_) => _choose(item, incoming),
                ),
            ],
          ),
      ],
    );
  }

  Widget _selection(BookWorkBranch source, List<BookWorkMergeItem> items) {
    final conflicts = [
      for (final item in items)
        if (item.conflict && item.blockedReason == null) item,
    ];
    final clean = [
      for (final item in items)
        if (!item.conflict && item.blockedReason == null)
          item.incoming.chapter.id,
    ];
    final all = clean.every((id) => _choices[id] == true);
    final visible = _conflictsOnly ? conflicts : items;
    return ListView.builder(
      key: PageStorageKey((source.id, _conflictsOnly)),
      itemCount: visible.length + 1,
      itemBuilder: (context, index) {
        if (index > 0) return _choiceRow(visible[index - 1]);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '从「${source.name}」合入「${widget.target.name}」',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            if (items.isEmpty)
              const Text('来源分支没有可合入的新变化。')
            else
              const Text('选中章节会采用来源的正文和设定，每章新增一个版本。来源分支和两边的历史都会保留。'),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (widget.sources.length > 1)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            _source = null;
                            _items = null;
                            _error = null;
                          }),
                    child: const Text('更换来源'),
                  ),
                if (clean.length > 1 && !_conflictsOnly)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => setState(() {
                            for (final id in clean) {
                              _choices[id] = !all;
                            }
                          }),
                    child: Text(all ? '取消全选无冲突章节' : '全选无冲突章节'),
                  ),
                if (conflicts.isNotEmpty && items.length > conflicts.length)
                  FilterChip(
                    label: Text('只看冲突 · ${conflicts.length}'),
                    selected: _conflictsOnly,
                    onSelected: _busy
                        ? null
                        : (value) => setState(() => _conflictsOnly = value),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final source = _source;
    final items = _items;
    final comparison = _comparison;
    final ids = {
      for (final choice in _choices.entries)
        if (choice.value) choice.key,
    };
    final pending =
        items
            ?.where(
              (item) =>
                  item.conflict &&
                  item.blockedReason == null &&
                  !_choices.containsKey(item.incoming.chapter.id),
            )
            .length ??
        0;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: _workDialog(
        context,
        title: comparison?.item.incoming.chapter.title ?? '合并分支',
        busy: _busy,
        message: _error,
        content: comparison != null
            ? _MergeCompareView(
                data: comparison,
                source: source!.name,
                target: widget.target.name,
              )
            : source == null
            ? _sourceList()
            : _selection(source, items!),
        actions: [
          TextButton(
            onPressed: _saving ? null : _back,
            child: Text(comparison != null ? '返回选择' : '取消'),
          ),
          if (comparison != null) ...[
            OutlinedButton(
              onPressed: () => _choose(comparison.item, false),
              child: const Text('保留当前'),
            ),
            FilledButton(
              onPressed: () => _choose(comparison.item, true),
              child: const Text('采用来源'),
            ),
          ] else if (items?.isNotEmpty ?? false)
            FilledButton(
              onPressed: _busy || pending > 0 || ids.isEmpty
                  ? null
                  : () => _merge(ids),
              child: Text(
                pending > 0 ? '还有 $pending 处冲突待选' : '确认合并 ${ids.length} 章',
              ),
            ),
        ],
      ),
    );
  }
}

final class _MergeCompareView extends StatelessWidget {
  const _MergeCompareView({
    required this.data,
    required this.source,
    required this.target,
  });
  final _MergeComparison data;
  final String source, target;

  // Common boundaries give context even when the first change is far down a chapter.
  int _firstDifference() {
    final a = data.current.text;
    final b = data.incoming.text;
    var index = 0;
    while (index < a.length &&
        index < b.length &&
        a.codeUnitAt(index) == b.codeUnitAt(index)) {
      index++;
    }
    if (!versionTextBoundary(a, index) || !versionTextBoundary(b, index)) {
      index--;
    }
    return index;
  }

  Widget _side(BuildContext context, String title, _MergeSide side, int start) {
    final theme = Theme.of(context);
    final text = side.text;
    var from = (start - 80).clamp(0, text.length);
    var until = (start + 240).clamp(0, text.length);
    if (!versionTextBoundary(text, from)) from--;
    if (!versionTextBoundary(text, until)) until++;
    final full = from == 0 && until == text.length;
    return ColoredBox(
      color: theme.colorScheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            if (data.current.text != data.incoming.text) ...[
              if (!full) const Text('首处变化附近'),
              SelectableText(text.substring(from, until)),
              if (!full)
                ExpansionTile(
                  title: const Text('展开全文'),
                  tilePadding: EdgeInsets.zero,
                  children: [SelectableText(text)],
                ),
            ] else
              const Text('两边正文相同'),
            const Divider(),
            Text('本章可见的设定与提纲', style: theme.textTheme.labelLarge),
            if (side.notes.isEmpty) const Text('暂无可见记录'),
            for (final note in side.notes) ...[
              const SizedBox(height: 8),
              Text(
                [
                  note.entry.displayTitle,
                  if (note.entry.perspective.isNotEmpty) note.entry.perspective,
                  if (note.entry.activeChapters case final range?)
                    storyChapterWindowLabel(note.entry.kind, range),
                  if (note.entry.retiredFrom case final first?) '第 $first 章起废止',
                  if (note.entry.locked) '已锁定',
                  note.review.label,
                ].join(' · '),
                style: theme.textTheme.labelMedium,
              ),
              Text(note.entry.content),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final start = _firstDifference();
    final current = _side(
      context,
      data.item.current == null ? '当前 · 原文' : '当前 · $target',
      data.current,
      start,
    );
    final incoming = _side(context, '来源 · $source', data.incoming, start);
    return LayoutBuilder(
      builder: (_, constraints) => SingleChildScrollView(
        child: constraints.maxWidth < 680
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [current, const SizedBox(height: 12), incoming],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: current),
                  const SizedBox(width: 12),
                  Expanded(child: incoming),
                ],
              ),
      ),
    );
  }
}

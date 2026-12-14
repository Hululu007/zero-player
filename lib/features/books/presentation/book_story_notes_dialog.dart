part of 'book_chapter_version_dialog.dart';

Future<BookStoryEntry?> showBookStoryEditor(
  BuildContext context, {
  required BookStoryEntryKind kind,
  required String revision,
  required bool Function() allowed,
  required Listenable accessChanges,
  BookStoryEntry? existing,
  int? chapterLimit,
  bool pageRange = false,
  StoryChapterWindow? outlineWindow,
  bool fixedOutlineWindow = false,
}) => showDialog<BookStoryEntry>(
  context: context,
  builder: (_) => _versionAccess(
    allowed,
    accessChanges,
    _StoryEditor(
      kind,
      existing,
      revision,
      chapterLimit: chapterLimit,
      pageRange: pageRange,
      requireWindow: outlineWindow != null,
      initialWindow: outlineWindow,
      fixedOutlineWindow: fixedOutlineWindow,
    ),
  ),
);

final class _StoryNotesDialog extends StatefulWidget {
  const _StoryNotesDialog(
    this.variants,
    this.branchId,
    this.revision,
    this.token,
    this.allowed,
    this.accessChanges,
  );
  final BookChapterVariants variants;
  final String branchId, revision;
  final CancellationToken token;
  final bool Function() allowed;
  final Listenable accessChanges;

  @override
  State<_StoryNotesDialog> createState() => _StoryNotesState();
}

final class _StoryNotesState extends State<_StoryNotesDialog> {
  List<BookStoryEntry> _entries = [];
  var _query = BookStoryQuery('');
  String? _error;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
  }

  Future<void> _refresh([Future<void> Function()? action]) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action?.call();
      final entries = await widget.variants.storyEntries(
        branchId: widget.branchId,
        revision: widget.revision,
        token: widget.token,
      );
      if (mounted && widget.allowed()) setState(() => _entries = entries);
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) setState(() => _error = error.message);
    } on Exception {
      if (mounted && widget.allowed()) setState(() => _error = '设定与提纲暂不可用');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit(
    BookStoryEntryKind kind, [
    BookStoryEntry? existing,
  ]) async {
    final edited = await showBookStoryEditor(
      context,
      kind: kind,
      revision: widget.revision,
      allowed: widget.allowed,
      accessChanges: widget.accessChanges,
      existing: existing,
    );
    if (edited == null || !mounted || !widget.allowed()) return;
    await _refresh(
      () => widget.variants.saveStoryEntry(
        branchId: widget.branchId,
        revision: widget.revision,
        token: widget.token,
        entry: edited,
        expected: existing?.digest,
      ),
    );
  }

  Future<void> _lock(BookStoryEntry entry) => _refresh(
    () => widget.variants.lockStoryEntry(
      branchId: widget.branchId,
      revision: widget.revision,
      token: widget.token,
      id: entry.id,
      locked: !entry.locked,
      expected: entry.digest,
    ),
  );

  Widget _entryTile(BookStoryEntry entry, BookStoryReview review) {
    final fact = entry.kind == BookStoryEntryKind.fact;
    final description = [
      fact ? '设定' : '提纲',
      if (entry.perspective.isNotEmpty) entry.perspective,
      if (entry.activeChapters case final range?)
        _storyChapterWindowLabel(range),
      review.label,
    ].join(' · ');
    return ListTile(
      title: Text(entry.displayTitle),
      subtitle: Text(
        '$description\n${entry.content}',
        maxLines: 4,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: _busy ? null : () => _edit(entry.kind, entry),
      trailing: IconButton(
        tooltip: entry.locked ? '解除锁定' : '锁定条目',
        icon: Icon(entry.locked ? Icons.lock : Icons.lock_open_outlined),
        onPressed: _busy ? null : () => _lock(entry),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final review = reviewBookStory(
      _entries.map((entry) => (entry: entry, revision: widget.revision)),
    );
    final results = _entries
        .where(
          (entry) => _query.matches(
            entry,
            chapterTitle: widget.variants.chapter.title,
          ),
        )
        .toList();
    return AlertDialog(
      title: const Text('设定与提纲'),
      scrollable: true,
      content: SizedBox(
        width: 550,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('范围 · ${widget.variants.chapter.title}的选区分支'),
            if (_entries.isNotEmpty)
              TextField(
                decoration: const InputDecoration(labelText: '检索人物、别名或提纲'),
                onChanged: (value) =>
                    setState(() => _query = BookStoryQuery(value)),
              ),
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?) Text(error),
            if (!_busy && _error == null && results.isEmpty)
              Text(_query.isEmpty ? '暂无书写记录' : '当前范围无匹配条目'),
            if (results.isNotEmpty)
              SizedBox(
                height: (MediaQuery.sizeOf(context).height * .34).clamp(
                  115,
                  320,
                ),
                child: ListView.builder(
                  itemCount: results.length,
                  itemBuilder: (_, index) {
                    final entry = results[index];
                    return _entryTile(entry, review[entry.id]!);
                  },
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        TextButton(
          onPressed: _busy ? null : () => _edit(BookStoryEntryKind.outline),
          child: const Text('添加提纲'),
        ),
        FilledButton(
          onPressed: _busy ? null : () => _edit(BookStoryEntryKind.fact),
          child: const Text('添加设定'),
        ),
      ],
    );
  }
}

final class _StoryEditor extends StatefulWidget {
  const _StoryEditor(
    this.kind,
    this.entry,
    this.revision, {
    this.dependencyOptions = const [],
    this.chapterLimit,
    this.pageRange = false,
    this.initialWindow,
    this.requireWindow = false,
    this.fixedOutlineWindow = false,
  });
  final BookStoryEntryKind kind;
  final BookStoryEntry? entry;
  final String revision;
  final List<BookWorkStoryNote> dependencyOptions;
  final int? chapterLimit;
  final bool pageRange;
  final StoryChapterWindow? initialWindow;
  final bool requireWindow;
  final bool fixedOutlineWindow;
  @override
  State<_StoryEditor> createState() => _StoryEditorState();
}

final class _StoryEditorState extends State<_StoryEditor> {
  late final _dependencies = <String, String>{...?widget.entry?.dependencies};
  var _dependencyQuery = BookStoryQuery('');
  late final _subject = TextEditingController(text: widget.entry?.subject);
  late final _entity = TextEditingController(text: widget.entry?.entity);
  late final _aliases = TextEditingController(
    text: widget.entry?.aliases.join('，'),
  );
  late final _property = TextEditingController(text: widget.entry?.property);
  late final _perspective = TextEditingController(
    text: widget.entry?.perspective,
  );
  late final _content = TextEditingController(text: widget.entry?.content);
  late final _activeFirst = TextEditingController(
    text: _initialWindow?.first.toString(),
  );
  late final _activeLast = TextEditingController(
    text: _initialWindow?.last?.toString(),
  );
  StoryChapterWindow? get _initialWindow =>
      widget.entry?.activeChapters ?? widget.initialWindow;
  late bool _checked =
      widget.entry?.revision == widget.revision && widget.entry!.checked;
  bool get _fact => widget.kind == BookStoryEntryKind.fact;
  bool get _editable => widget.entry?.locked != true;

  void _findDependency(String value) => setState(() {
    _dependencyQuery = BookStoryQuery(value);
  });

  void _changeDependencies(VoidCallback change) => setState(() {
    change();
    _checked = false;
  });

  bool get _filled =>
      _subject.text.trim().isNotEmpty &&
      _content.text.trim().isNotEmpty &&
      (!_fact || _property.text.trim().isNotEmpty);
  List<String> get _names => _aliases.text
      .split(RegExp('[,，]'))
      .map((name) => name.trim())
      .where((name) => name.isNotEmpty)
      .toSet()
      .toList();

  bool get _hasWindow =>
      _activeFirst.text.trim().isNotEmpty || _activeLast.text.trim().isNotEmpty;

  StoryChapterWindow? get _activeChapters {
    if (!_hasWindow) return null;
    final limit = widget.chapterLimit ?? bookChapterCatalogLimit;
    final first = int.tryParse(_activeFirst.text.trim());
    final last = int.tryParse(_activeLast.text.trim());
    if (first == null ||
        first < 1 ||
        first > limit ||
        !_fact && last == null ||
        _activeLast.text.trim().isNotEmpty &&
            (last == null || last < first || last > limit)) {
      return null;
    }
    return (first: first, last: last);
  }

  void _submit() => Navigator.pop(
    context,
    BookStoryEntry(
      id: widget.entry?.id ?? '',
      kind: widget.kind,
      subject: _subject.text.trim(),
      entity: _fact ? _entity.text.trim() : '',
      property: _property.text.trim(),
      perspective: _perspective.text.trim(),
      content: _content.text.trim(),
      aliases: _names,
      checked: _checked,
      dependencies: Map.unmodifiable(_dependencies),
      activeChapters: _activeChapters,
    ),
  );

  Widget _field(
    TextEditingController value,
    String label, {
    int max = 80,
    int lines = 1,
    TextInputType? input,
    String? help,
    String? error,
  }) => TextField(
    controller: value,
    readOnly: !_editable,
    maxLength: max,
    maxLines: lines,
    keyboardType: input,
    decoration: InputDecoration(
      labelText: label,
      helperText: help,
      helperMaxLines: 2,
      errorText: error,
      counterText: '',
    ),
    onChanged: (_) => setState(() => _checked = false),
  );

  @override
  void dispose() {
    for (final value in [
      _subject,
      _entity,
      _aliases,
      _property,
      _perspective,
      _content,
      _activeFirst,
      _activeLast,
    ]) {
      value.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final aliasesValid =
        _names.length <= 12 && _names.every((name) => name.length <= 80);
    final entityValid =
        _entity.text.trim().length <= BookStoryEntry.maxEntityLength;
    final windowValid =
        !_hasWindow && !widget.requireWindow || _activeChapters != null;
    return AlertDialog(
      title: Text(_fact ? '设定' : '提纲'),
      scrollable: true,
      content: SizedBox(
        width: 485,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _field(_subject, _fact ? '人物或事物' : '提纲名称'),
            if (_fact) ...[
              _field(
                _entity,
                '同名区分（可选）',
                max: BookStoryEntry.maxEntityLength,
                help: '同一人物沿用同一区分名称，例如“北门的阿青”',
                error: entityValid ? null : '区分名称最多 80 个字符',
              ),
              _field(_aliases, '别名（逗号分隔）', max: 971),
              if (!aliasesValid) const Text('最多 12 个别名，每个限 80 字符'),
              _field(_property, '属性或关系'),
              _field(_perspective, '知情人（可选）'),
            ],
            if (widget.fixedOutlineWindow && _initialWindow != null)
              Text('第 ${_initialWindow!.first}–${_initialWindow!.last} 章')
            else if (_fact && widget.chapterLimit != null ||
                _initialWindow != null ||
                widget.requireWindow ||
                _hasWindow)
              _chapterWindowFields(windowValid),
            _field(_content, _fact ? '设定内容' : '提纲内容', max: 3000, lines: 4),
            if (_dependencies.isNotEmpty ||
                widget.dependencyOptions.any(
                  (note) =>
                      note.entry.kind == BookStoryEntryKind.fact &&
                      note.entry.id != widget.entry?.id,
                ))
              _dependencyFields(),
            CheckboxListTile(
              title: const Text('已核对当前修订'),
              value: _checked,
              onChanged: _editable
                  ? (value) => setState(() => _checked = value == true)
                  : null,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_editable ? '取消' : '关闭'),
        ),
        if (_editable)
          FilledButton(
            onPressed: _filled && aliasesValid && entityValid && windowValid
                ? _submit
                : null,
            child: const Text('保存'),
          ),
      ],
    );
  }

  Widget _chapterWindowFields(bool windowValid) => ExpansionTile(
    title: Text(
      !_fact
          ? '提纲覆盖章节'
          : widget.pageRange
          ? '生效页面（可选）'
          : '生效章节（可选）',
    ),
    initiallyExpanded: _initialWindow != null,
    tilePadding: EdgeInsets.zero,
    children: [
      Row(
        children: [
          Expanded(
            child: _field(
              _activeFirst,
              widget.pageRange ? '起始页' : '起始章',
              max: 5,
              input: TextInputType.number,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: _field(
              _activeLast,
              widget.pageRange ? '结束页（含）' : '结束章（含）',
              max: 5,
              input: TextInputType.number,
            ),
          ),
        ],
      ),
      if (!windowValid)
        Text(
          '请输入 1–${widget.chapterLimit ?? bookChapterCatalogLimit} 之间的有效${widget.pageRange ? '页码' : '章序号'}',
        ),
    ],
  );
}

String _storyChapterWindowLabel(StoryChapterWindow range) => range.last == null
    ? '第 ${range.first} 章起生效'
    : '第 ${range.first}–${range.last} 章生效';

String storyChapterWindowLabel(
  BookStoryEntryKind kind,
  StoryChapterWindow range,
) => kind == BookStoryEntryKind.outline
    ? '覆盖第 ${range.first}–${range.last} 章'
    : _storyChapterWindowLabel(range);

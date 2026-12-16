part of 'book_chapter_version_dialog.dart';

typedef _WorkStoryEditing = ({
  BookChapterVariants variants,
  BookWorkBranch branch,
  List<BookWorkChapter> chapters,
  BookChapter? writableOriginal,
  CancellationToken token,
});

typedef _StoryEditChapter = ({BookChapter chapter, String? revision});

typedef ExtractWorkStoryFacts =
    Future<BookWorkBranch?> Function(
      BuildContext context,
      BookWorkBranch expected,
      List<BookWorkStoryNote> visibleNotes,
      CancellationToken token,
    );

typedef GenerateWorkStoryStage =
    Future<BookWorkBranch?> Function(
      BuildContext context,
      BookWorkBranch expected,
      BookWorkStoryNote outline,
      CancellationToken token,
    );

typedef _WorkChapterContinuity = ({
  BookChapter chapter,
  BookWorkReading reading,
  String provenance,
  String? Function() stageSummary,
  VoidCallback tryChapter,
  VoidCallback? configureReading,
  VoidCallback? reviewPatch,
  bool enabled,
  String? status,
  VersionAnchor? evidence,
  Future<BookWorkStoryCitation> Function(BookWorkStoryNote, CancellationToken)
  readEvidence,
  ValueChanged<BookWorkStoryCitation> openEvidence,
  ExtractWorkStoryFacts? extractFacts,
  GenerateWorkStoryStage? generateStage,
});

Future<BookWorkBranch?> showBookWorkChapterContinuity(
  BuildContext context, {
  required BookWorkReading reading,
  required BookChapterVariants variants,
  required CancellationToken token,
  required bool Function() allowed,
  required Listenable accessChanges,
  required String provenance,
  required VoidCallback tryChapter,
  VoidCallback? configureReading,
  VoidCallback? reviewPatch,
  bool enabled = false,
  String? status,
  required ValueChanged<BookWorkStoryCitation> openEvidence,
  VersionAnchor? evidence,
  ExtractWorkStoryFacts? extractFacts,
  GenerateWorkStoryStage? generateStage,
}) async {
  final current = reading.chapterNumber(variants.chapter);
  if (current == 0 || !allowed()) return null;
  final stageSummary = reading.hasAdopted(variants.chapter)
      ? (await reading.read(variants.chapter, token)).stageSummary
      : null;
  _WorkStoryEditing? editing;
  if (reading.live case (:final branch, :final revision)) {
    final active = await variants.editableWorkBranch(branch, revision, token);
    if (active != null) {
      final edition = await variants.workEdition(branch, revision, token);
      editing = (
        variants: variants,
        branch: active,
        chapters: edition.changed,
        writableOriginal: variants.chapter,
        token: token,
      );
    }
  }
  if (!context.mounted || !allowed()) return null;
  return _showWorkStory(
    context,
    catalog: reading.chapters,
    currentChapter: current,
    load: (first, last, request) => withLinkedCancellation(
      token,
      request,
      (active) => reading.storyIndex(first, last, active),
    ),
    allowed: allowed,
    accessChanges: accessChanges,
    editing: editing,
    continuity: (
      chapter: variants.chapter,
      reading: reading,
      provenance: provenance,
      stageSummary: () =>
          reading.visibleStageSummary(variants.chapter, stageSummary),
      tryChapter: tryChapter,
      configureReading: configureReading,
      reviewPatch: reviewPatch,
      enabled: enabled,
      status: status,
      evidence: evidence,
      readEvidence: reading.storyCitation,
      openEvidence: openEvidence,
      extractFacts: extractFacts,
      generateStage: generateStage,
    ),
  );
}

Future<BookWorkBranch?> _showWorkStory(
  BuildContext context, {
  required List<BookChapter> catalog,
  required int currentChapter,
  required Future<BookWorkStoryIndex> Function(int, int, CancellationToken)
  load,
  required bool Function() allowed,
  required Listenable accessChanges,
  _WorkStoryEditing? editing,
  _WorkChapterContinuity? continuity,
}) => showDialog<BookWorkBranch>(
  context: context,
  builder: (_) => _versionAccess(
    allowed,
    accessChanges,
    _WorkStoryDialog(
      currentChapter: currentChapter,
      catalog: catalog,
      load: load,
      allowed: allowed,
      accessChanges: accessChanges,
      editing: editing,
      continuity: continuity,
    ),
  ),
);

final class _WorkStoryDialog extends StatefulWidget {
  const _WorkStoryDialog({
    required this.currentChapter,
    required this.catalog,
    required this.load,
    required this.allowed,
    required this.accessChanges,
    this.editing,
    this.continuity,
  });

  final int currentChapter;
  final List<BookChapter> catalog;
  final Future<BookWorkStoryIndex> Function(int, int, CancellationToken) load;
  final bool Function() allowed;
  final Listenable accessChanges;
  final _WorkStoryEditing? editing;
  final _WorkChapterContinuity? continuity;

  @override
  State<_WorkStoryDialog> createState() => _WorkStoryState();
}

final class _WorkStoryState extends State<_WorkStoryDialog> {
  late final _first = TextEditingController(text: '${widget.currentChapter}');
  late final _last = TextEditingController(text: '${widget.currentChapter}');
  final _search = TextEditingController();
  final _lifetime = CancellationToken();
  BookWorkStoryIndex? _index;
  BookWorkStoryLookup? _lookup;
  var _query = BookStoryQuery('');
  bool _related = false;
  String? _error;
  bool _busy = false;
  late final _editableChapters = <String, _StoryEditChapter>{
    if (widget.editing?.writableOriginal case final chapter?)
      chapter.id: (chapter: chapter, revision: null),
    for (final item in widget.editing?.chapters ?? const <BookWorkChapter>[])
      item.chapter.id: (chapter: item.chapter, revision: item.revision),
  };

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _lifetime.cancel();
    _first.dispose();
    _last.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final first = int.tryParse(_first.text.trim());
    final last = int.tryParse(_last.text.trim());
    final limit = widget.continuity == null
        ? widget.catalog.length
        : widget.currentChapter;
    if (first == null ||
        last == null ||
        first < 1 ||
        first > last ||
        last > limit) {
      setState(() => _error = '请输入 1–$limit 之间的起止章序号');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.load(first, last, _lifetime);
      if (mounted) {
        setState(() {
          _index = result;
          _lookup = BookWorkStoryLookup(result.notes);
        });
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on Exception {
      if (mounted) setState(() => _error = '此范围的设定与提纲暂不可用');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _rangeField(TextEditingController controller, String label) =>
      TextField(
        controller: controller,
        keyboardType: TextInputType.number,
        enabled: !_busy,
        decoration: InputDecoration(labelText: label),
        onChanged: (_) => setState(() {
          _index = null;
          _lookup = null;
          _error = null;
        }),
      );

  Widget _note(BookWorkStoryHit hit) {
    final (:note, :basis) = hit;
    final entry = note.entry;
    final fact = entry.kind == BookStoryEntryKind.fact;
    final description = [
      note.chapter.title,
      fact ? '设定' : '提纲',
      if (entry.perspective.isNotEmpty) entry.perspective,
      if (entry.activeChapters case final range?)
        storyChapterWindowLabel(entry.kind, range),
      if (entry.retiredFrom case final first?) '第 $first 章起废止',
      if (entry.draftEvidence != null) '附正文选区证据',
      if (entry.locked) '已锁定',
      note.review.label,
      if (basis != null)
        '关联依据 ${basis.chapter.title} · ${basis.entry.displayTitle}',
    ].join(' · ');
    final chapter = _editableChapters[note.chapter.id];
    final stage = !fact && entry.activeChapters?.last != null
        ? widget.continuity?.generateStage
        : null;
    final tile = ListTile(
      title: Text(entry.displayTitle),
      subtitle: Text('$description\n${entry.content}'),
      onTap: _busy || chapter == null
          ? null
          : () => _edit(chapter, entry.kind, entry),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_hasStoryReasons(note))
            IconButton(
              icon: const Icon(Icons.account_tree_outlined),
              tooltip: '查看衔接依据',
              onPressed: _busy
                  ? null
                  : () => _showStoryReasons(note, basis: basis),
            ),
          if (chapter != null)
            IconButton(
              icon: Icon(entry.locked ? Icons.lock : Icons.lock_open_outlined),
              tooltip: entry.locked ? '解除锁定' : '锁定条目',
              onPressed: _busy ? null : () => _toggleStoryLock(note),
            ),
        ],
      ),
    );
    if (stage == null || widget.editing == null) return tile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        tile,
        TextButton(
          onPressed: _busy
              ? null
              : () => _change(
                  (editing, token) =>
                      stage(context, editing.branch, note, token),
                ),
          child: const Text('按提纲生成阶段稿'),
        ),
      ],
    );
  }

  List<_StoryEditChapter> get _visibleEditableChapters {
    if (_index == null || _editableChapters.isEmpty) return const [];
    final start = int.parse(_first.text.trim()) - 1;
    final end = int.parse(_last.text.trim());
    return [
      for (final item in widget.catalog.getRange(start, end))
        ?_editableChapters[item.id],
    ];
  }

  Future<void> _add(BookStoryEntryKind kind) async {
    final chapters = _visibleEditableChapters;
    if (chapters.isEmpty || !widget.allowed()) return;
    if (widget.continuity case final current?) {
      final chapter = chapters
          .where((item) => item.chapter.id == current.chapter.id)
          .firstOrNull;
      if (chapter != null) await _edit(chapter, kind);
      return;
    }
    final chapter = chapters.length == 1
        ? chapters.single
        : await showDialog<_StoryEditChapter>(
            context: context,
            builder: (dialog) => _versionAccess(
              widget.allowed,
              widget.accessChanges,
              SimpleDialog(
                title: const Text('选择记录所在章节'),
                children: [
                  for (final item in chapters)
                    SimpleDialogOption(
                      onPressed: () => Navigator.pop(dialog, item),
                      child: Text(item.chapter.title),
                    ),
                ],
              ),
            ),
          );
    if (mounted && chapter != null && widget.allowed()) {
      await _edit(chapter, kind);
    }
  }

  Future<void> _edit(
    _StoryEditChapter chapter,
    BookStoryEntryKind kind, [
    BookStoryEntry? existing,
  ]) async {
    final continuity = widget.continuity;
    final current = continuity?.chapter.id == chapter.chapter.id;
    final stage =
        continuity != null &&
        current &&
        existing == null &&
        kind == BookStoryEntryKind.outline;
    final entry = await showDialog<BookStoryEntry>(
      context: context,
      builder: (_) => _versionAccess(
        widget.allowed,
        widget.accessChanges,
        _StoryEditor(
          kind,
          existing,
          chapter.revision ?? '',
          dependencyOptions: _index?.notes ?? const [],
          chapterLimit: widget.catalog.length,
          requireWindow:
              stage ||
              kind == BookStoryEntryKind.outline &&
                  existing?.activeChapters != null,
          initialWindow: current && existing == null
              ? (
                  first: widget.currentChapter,
                  last: stage ? widget.currentChapter : null,
                )
              : null,
        ),
      ),
    );
    if (!mounted || entry == null || !widget.allowed()) return;
    if (existing case final original?
        when original.kind == BookStoryEntryKind.fact) {
      final source = _index?.notes
          .where((note) => note.entry.id == original.id)
          .firstOrNull;
      if (source != null &&
          !await _reviewStoryImpact(source, action: '核对影响后保存')) {
        return;
      }
      if (!mounted) return;
    }
    await _change(
      (editing, token) => editing.variants.saveWorkStoryEntry(
        expected: editing.branch,
        chapterId: chapter.chapter.id,
        entry: entry,
        entryDigest: existing?.digest,
        token: token,
        evidence: current && existing == null && kind == BookStoryEntryKind.fact
            ? continuity?.evidence
            : null,
      ),
    );
  }

  Future<void> _change(
    Future<BookWorkBranch?> Function(_WorkStoryEditing, CancellationToken)
    action,
  ) async {
    final editing = widget.editing;
    if (_busy || editing == null || !widget.allowed()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final updated = await withLinkedCancellation(
        editing.token,
        _lifetime,
        (token) => action(editing, token),
      );
      if (updated != null && mounted && widget.allowed()) {
        Navigator.pop(context, updated);
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) setState(() => _error = error.message);
    } on Exception {
      if (mounted && widget.allowed()) setState(() => _error = '设定保存失败，请重试');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _storyResultList(List<BookWorkStoryHit> results) => SizedBox(
    height: (MediaQuery.sizeOf(context).height * .35).clamp(100, 340),
    child: ListView.builder(
      itemCount: results.length,
      itemBuilder: (_, position) => _note(results[position]),
    ),
  );

  List<BookWorkStoryHit> _storyResults(String? current) {
    final found =
        _lookup?.search(_query, related: _related).toList() ??
        const <BookWorkStoryHit>[];
    if (current == null) return found;
    return [
      ...found.where(
        (hit) => hit.basis == null && hit.note.chapter.id == current,
      ),
      ...found.where(
        (hit) => hit.basis == null && hit.note.chapter.id != current,
      ),
      ...found.where((hit) => hit.basis != null),
    ];
  }

  Widget _storyScopeHeader(_WorkChapterContinuity continuity) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(continuity.provenance),
      if (continuity.configureReading case final configure?)
        Wrap(
          spacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (continuity.reviewPatch case final review?)
              FilledButton.icon(
                onPressed: () {
                  review();
                  Navigator.pop(context);
                },
                icon: const Icon(Icons.difference_outlined),
                label: const Text('对照修正稿'),
              ),
            TextButton.icon(
              onPressed: () {
                configure();
                Navigator.pop(context);
              },
              icon: const Icon(Icons.auto_fix_high_outlined),
              label: Text(continuity.enabled ? '随读修正设置' : '开启随读修正'),
            ),
            if (continuity.status case final status?) Text(status),
          ],
        ),
      if (continuity.reading.stageInputsChangedForChapter(continuity.chapter))
        const Text('本章采用稿的依据已变化，需要重审'),
      if (continuity.stageSummary() case final summary?)
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: const Text('采用稿摘要'),
          children: [SelectableText(summary)],
        ),
      BookWorkStageHistoryEntry(
        reading: continuity.reading,
        before: widget.currentChapter + 1,
        allowed: widget.allowed,
        changes: widget.accessChanges,
      ),
      const Text('默认查阅本章。可选择截至本章的范围核对前因。'),
      if (continuity.evidence case final evidence?)
        Text(evidence.quote, maxLines: 4, overflow: TextOverflow.ellipsis),
      if (continuity.extractFacts case final extract?
          when widget.editing != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: _busy
                ? null
                : () => _change(
                    (editing, token) => extract(
                      context,
                      editing.branch,
                      _index?.notes ?? const [],
                      token,
                    ),
                  ),
            child: const Text('提取候选设定'),
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final index = _index;
    final continuity = widget.continuity;
    final notes = index?.notes ?? const [];
    final results = _storyResults(continuity?.chapter.id);
    return AlertDialog(
      constraints: const BoxConstraints(maxWidth: 880),
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      title: Text(continuity == null ? '跨章设定与提纲' : '本章衔接'),
      scrollable: true,
      content: SizedBox(
        width: 820,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (continuity == null)
              const Text('默认查阅当前章。扩大范围可能看到后续情节。')
            else
              _storyScopeHeader(continuity),
            Row(
              children: [
                Expanded(child: _rangeField(_first, '起始章序号')),
                const SizedBox(width: 16),
                Expanded(child: _rangeField(_last, '结束章序号')),
              ],
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_error case final message?) Text(message),
            if (index != null && index.withoutNotes > 0)
              Text('${index.withoutNotes} 章暂无设定或提纲记录，待核对'),
            if (notes.isNotEmpty)
              TextField(
                controller: _search,
                decoration: const InputDecoration(
                  labelText: '检索人物、别名或提纲',
                  hintText: '可用空格组合人物、线索和章节',
                ),
                onChanged: (value) =>
                    setState(() => _query = BookStoryQuery(value)),
              ),
            if (!_query.isEmpty &&
                notes.any((note) => note.entry.dependencies.isNotEmpty))
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: FilterChip(
                  label: const Text('沿依赖查找'),
                  tooltip: '组合设定及其登记依据中的线索',
                  selected: _related,
                  onSelected: (value) => setState(() => _related = value),
                ),
              ),
            if (notes.isNotEmpty && results.isEmpty) const Text('当前范围无匹配条目'),
            if (results.isNotEmpty) _storyResultList(results),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        if (continuity != null)
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    continuity.tryChapter();
                    Navigator.pop(context);
                  },
            child: const Text('只试写本章'),
          ),
        if (_visibleEditableChapters.any(
          (item) =>
              continuity == null || item.chapter.id == continuity.chapter.id,
        )) ...[
          TextButton(
            onPressed: _busy ? null : () => _add(BookStoryEntryKind.outline),
            child: Text(continuity == null ? '添加提纲' : '阶段提纲'),
          ),
          TextButton(
            onPressed: _busy ? null : () => _add(BookStoryEntryKind.fact),
            child: const Text('添加设定'),
          ),
        ],
        FilledButton.tonal(
          onPressed: _busy ? null : _load,
          child: const Text('查阅所选章节'),
        ),
      ],
    );
  }
}

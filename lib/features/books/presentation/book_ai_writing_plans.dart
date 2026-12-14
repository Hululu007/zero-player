part of 'book_chapter_version_dialog.dart';

typedef BookAiWritingChoice = ({
  BookWorkStoryNote? outline,
  BookWorkStageTask? task,
  bool generateOutline,
  int through,
  BookWorkStageRange? next,
  String? repairOf,
});

Future<BookAiWritingChoice?> showBookAiWritingPlans(
  BuildContext context, {
  required BookWorkReading reading,
  required int currentChapter,
  required CancellationToken lifetime,
  required bool Function() allowed,
  required Listenable changes,
  int? initialThrough,
  BookWorkStageRepair? repair,
}) => showDialog<BookAiWritingChoice>(
  context: context,
  builder: (_) => _versionAccess(
    allowed,
    changes,
    _AiWritingPlans(
      reading,
      currentChapter,
      initialThrough ?? currentChapter,
      lifetime,
      allowed,
      changes,
      repair,
    ),
  ),
);

typedef _WritingPlans = ({
  List<BookWorkStoryNote> outlines,
  List<BookWorkStageTask> tasks,
  BookWorkWritingProgress progress,
});

final class _AiWritingPlans extends StatefulWidget {
  const _AiWritingPlans(
    this.reading,
    this.currentChapter,
    this.initialThrough,
    this.lifetime,
    this.allowed,
    this.changes,
    this.repair,
  );

  final BookWorkReading reading;
  final int currentChapter;
  final int initialThrough;
  final CancellationToken lifetime;
  final bool Function() allowed;
  final Listenable changes;
  final BookWorkStageRepair? repair;

  @override
  State<_AiWritingPlans> createState() => _AiWritingPlansState();
}

final class _AiWritingPlansState extends State<_AiWritingPlans> {
  late int _through = widget.initialThrough;
  late final _chapter = TextEditingController(text: '$_through');
  late Future<_WritingPlans> _plans = _load(_through);
  CancellationToken? _loading;
  String? _error;

  Future<_WritingPlans> _load(int through) async {
    _loading?.cancel();
    final token = _loading = CancellationToken();
    final reading = widget.reading;
    final branch = reading.live!;
    void check() {
      token.check();
      if (!widget.allowed()) throw const RequestCancelled();
    }

    return withLinkedCancellation(widget.lifetime, token, (request) async {
      check();
      final notes = await reading.writingOutlines(through, request);
      final tasks = await BookWorkStageTasks(
        reading.books.store,
      ).resumable(reading.book, branch, check);
      check();
      final repair = widget.repair;
      final outlines = [
        for (final item in notes)
          if (repair == null || repair.fits(item.entry)) item,
      ];
      final original = repair?.original;
      final position = outlines.indexWhere(
        (item) =>
            item.entry.id == original?.outlineId &&
            item.chapter.id == original?.outlineChapter,
      );
      if (position > 0) outlines.insert(0, outlines.removeAt(position));
      return (
        outlines: outlines,
        progress: reading.writingProgress(through, token: request),
        tasks: [
          for (final task in tasks)
            if (repair == null || task.scope.repairOf == repair.stage.revision)
              task,
        ],
      );
    });
  }

  void _search() {
    final number = int.tryParse(_chapter.text.trim());
    final reading = widget.reading;
    if (number == null || number < 1 || number > reading.chapters.length) {
      setState(() => _error = '请输入 1–${reading.chapters.length} 之间的章序号');
      return;
    }
    _lookThrough(number);
  }

  void _lookThrough(int number) {
    if (!widget.allowed()) return;
    setState(() {
      _through = number;
      _chapter.text = '$number';
      _error = null;
      _plans = _load(number);
    });
  }

  void _choose({
    BookWorkStoryNote? outline,
    BookWorkStageTask? task,
    bool generateOutline = false,
    BookWorkStageRange? next,
    String? repairOf,
    int? through,
  }) {
    if (widget.allowed()) {
      Navigator.pop(context, (
        outline: outline,
        task: task,
        generateOutline: generateOutline,
        through: through ?? _through,
        next: next,
        repairOf: repairOf,
      ));
    }
  }

  @override
  void dispose() {
    _loading?.cancel();
    _chapter.dispose();
    super.dispose();
  }

  Widget _planRow(_WritingPlans plans, int index) {
    if (index < plans.tasks.length) {
      final task = plans.tasks[index];
      final last = task.scope.range.last;
      final saved = task.browseThrough ?? last;
      final through = saved > last ? saved : last;
      return ListTile(
        leading: const Icon(Icons.play_circle_outline),
        title: Text('继续${task.scope.chapterLabel}任务'),
        subtitle: Text(
          '${task.completed.length}/${task.scope.chapterCount} 章已保存',
        ),
        onTap: () => _choose(
          task: task,
          through: through > _through ? through : _through,
        ),
      );
    }
    final outline = plans.outlines[index - plans.tasks.length];
    final range = outline.entry.activeChapters!;
    final last = range.last!;
    final next = last <= _through
        ? plans.progress.nextRange(range.first, last)
        : null;
    final count = plans.progress.counts(first: range.first, last: range.last);
    final repair = widget.repair;
    return ListTile(
      leading: const Icon(Icons.account_tree_outlined),
      isThreeLine: repair == null,
      title: Text(outline.entry.subject),
      subtitle: Text(
        repair != null
            ? '第 ${range.first}–${range.last} 章 · 核对重写范围'
            : '第 ${range.first}–${range.last} 章 · ${_counts(count)}\n'
                  '${next == null ? '核对写作范围' : '续写${_range(next)}'}',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () {
        if (repair != null || last <= _through) {
          _choose(outline: outline, next: next);
        } else {
          _choose(
            outline: outline,
            next: BookWorkStageScope.suggestRange(widget.reading, range),
            through: last,
          );
        }
      },
    );
  }

  String _range(BookWorkStageRange range) => range.first == range.last
      ? '第 ${range.first} 章'
      : '第 ${range.first}–${range.last} 章';

  String _counts(BookWorkWritingCounts count) =>
      '已采用 ${count.adopted} · 待重审 ${count.review} · 未采用 ${count.unwritten}'
      '${count.unavailable == 0 ? '' : ' · 暂不可用 ${count.unavailable}'}';

  Widget _progressRow(BookWorkWritingProgress progress) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('查阅至第 ${progress.through} 章'),
      Text(_counts(progress.counts())),
      BookWorkStageHistoryEntry(
        reading: widget.reading,
        before: progress.through + 1,
        allowed: widget.allowed,
        changes: widget.changes,
        needsRepair: true,
        onRepair: (revision) =>
            _choose(repairOf: revision, through: progress.through),
      ),
    ],
  );

  Widget _buildPlans() => FutureBuilder(
    future: _plans,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      if (snapshot.hasError) return const Center(child: Text('暂时无法读取提纲和任务'));
      final plans = snapshot.requireData;
      final count = plans.tasks.length + plans.outlines.length;
      final header = widget.repair == null ? 1 : 0;
      return ListView.builder(
        key: ValueKey(plans.progress.through),
        itemCount: (count == 0 ? 1 : count) + header,
        itemBuilder: (context, index) {
          if (index < header) return _progressRow(plans.progress);
          if (count == 0) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(
                widget.repair == null ? '此范围没有已保存的提纲或任务' : '请在本章衔接保存覆盖待重写章节的提纲',
              ),
            );
          }
          return _planRow(plans, index - header);
        },
      );
    },
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.repair == null ? '多章写作' : '重写受影响章节'),
    content: SizedBox(
      width: 520,
      height: (MediaQuery.sizeOf(context).height * .5).clamp(130.0, 410.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.reading.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          if (widget.repair case final repair?)
            Text('重写${repair.seed.chapterLabel}'),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _chapter,
                  keyboardType: TextInputType.number,
                  onSubmitted: (_) => _search(),
                  decoration: const InputDecoration(labelText: '查阅提纲至第几章'),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(onPressed: _search, child: const Text('查阅')),
            ],
          ),
          Wrap(
            children: [
              if (_through < widget.reading.chapters.length)
                TextButton(
                  onPressed: () => _lookThrough(widget.reading.chapters.length),
                  child: const Text('查到书末'),
                ),
              if (_through != widget.currentChapter)
                TextButton(
                  onPressed: () => _lookThrough(widget.currentChapter),
                  child: const Text('回到当前章范围'),
                ),
            ],
          ),
          if (_error case final message?) Text(message),
          Expanded(child: _buildPlans()),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      if (widget.repair == null) ...[
        OutlinedButton(onPressed: _choose, child: const Text('新建提纲')),
        FilledButton(
          onPressed: () => _choose(generateOutline: true),
          child: const Text('AI 生成提纲'),
        ),
      ],
    ],
  );
}

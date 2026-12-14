part of 'book_chapter_version_dialog.dart';

typedef BookWorkStageSetup = ({
  BookWorkStageScope scope,
  BookPromptOverride? prompt,
});

Future<BookWorkStageSetup?> chooseBookWorkStageScope(
  BuildContext context, {
  required BookStoryEntry outline,
  required List<BookChapter> catalog,
  required BookAssistantBudget limit,
  required bool Function() allowed,
  required Listenable changes,
  BookWorkStageRange? initial,
  Future<List<BookPromptTemplate>> Function()? loadPrompts,
  BookWorkReading? reading,
  BookWorkStageRepair? repair,
}) => showDialog<BookWorkStageSetup>(
  context: context,
  builder: (_) => _versionAccess(
    allowed,
    changes,
    _StageScopeDialog(
      outline,
      catalog,
      limit,
      allowed,
      changes,
      initial,
      loadPrompts,
      reading,
      repair,
    ),
  ),
);

final class _StageScopeDialog extends StatefulWidget {
  const _StageScopeDialog(
    this.outline,
    this.catalog,
    this.limit,
    this.allowed,
    this.changes,
    this.initial,
    this.loadPrompts,
    this.reading,
    this.repair,
  );
  final BookStoryEntry outline;
  final List<BookChapter> catalog;
  final BookAssistantBudget limit;
  final bool Function() allowed;
  final Listenable changes;
  final BookWorkStageRange? initial;
  final Future<List<BookPromptTemplate>> Function()? loadPrompts;
  final BookWorkReading? reading;
  final BookWorkStageRepair? repair;

  @override
  State<_StageScopeDialog> createState() => _StageScopeDialogState();
}

final class _StageScopeDialogState extends State<_StageScopeDialog> {
  late final _window = widget.outline.activeChapters!;
  bool get _completedOutline =>
      widget.reading != null && widget.initial == null;
  late final _first = TextEditingController(
    text:
        widget.initial?.first.toString() ??
        (_completedOutline ? '' : '${_window.first}'),
  );
  late final _last = TextEditingController(
    text:
        widget.initial?.last.toString() ??
        (_completedOutline ? '' : '${_window.last}'),
  );
  late final _facts = TextEditingController(
    text: '${widget.initial?.factsFrom ?? _window.first}',
  );
  late final _requests = TextEditingController(
    text: '${widget.repair?.seed.budget.requests ?? widget.limit.requests}',
  );
  late final _characters = TextEditingController(
    text: '${widget.repair?.seed.budget.characters ?? widget.limit.characters}',
  );
  late final _instructions = TextEditingController(
    text: widget.repair?.seed.instructions.stage,
  );
  final _dependencies = <int, TextEditingController>{};
  final _chapterGoals = <int, TextEditingController>{};
  BookWorkStageScope? _selection;
  String? _error;
  List<int>? _adoptedChapters;
  late String? _previousStage = widget.repair?.seed.previousStage;
  late BookPromptOverride? _prompt = widget.repair?.prompt;
  bool _allowOmittedRepairFacts = false;
  BookRewriteWorkflow _workflow = BookRewriteWorkflow.custom;

  int _number(TextEditingController field) =>
      int.tryParse(field.text.trim()) ?? 0;

  void _setRange() {
    try {
      final repair = widget.repair?.seed;
      final scope = BookWorkStageScope(
        range: (
          first: _number(_first),
          last: _number(_last),
          factsFrom: _number(_facts),
        ),
        dependencies: const {},
        budget: BookAssistantBudget(
          requests: _number(_requests),
          characters: _number(_characters),
        ),
        instructions: BookWorkStageInstructions(stage: _instructions.text),
        targets: repair?.targets ?? const [],
        repairOf: repair?.repairOf,
      );
      scope.validate(_window, widget.limit);
      _disposeDependencies();
      final removed = _chapterGoals.keys
          .where((number) => !scope.contains(number))
          .toList();
      for (final number in removed) {
        _chapterGoals.remove(number)!.dispose();
      }
      for (final number in scope.numbers) {
        _dependencies[number] = TextEditingController(
          text: repair == null
              ? (number == scope.range.first ? '' : '${number - 1}')
              : ([
                  ...repair.predecessors(number),
                  ...?repair.retainedDependencies[number],
                ]..sort()).join('，'),
        );
        _chapterGoals.putIfAbsent(
          number,
          () => TextEditingController(
            text: repair?.instructions.chapters[number],
          ),
        );
      }
      setState(() {
        if (widget.reading case final reading?) {
          final first = scope.range.first;
          _adoptedChapters =
              _adoptedChapters
                  ?.where(
                    (number) => reading.canUseAdoptedChapter(number, first),
                  )
                  .toList() ??
              repair?.adoptedChapters ??
              reading.adoptedChaptersBefore(first).take(1).toList();
          if (_previousStage case final revision?
              when reading.stageCheckpoint(revision, first)?.current != true) {
            _previousStage = null;
          }
        }
        _selection = scope;
        _error = null;
      });
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  Set<int> _parseDependencies(String value) {
    if (value.trim().isEmpty) return const {};
    return {
      for (final number in value.trim().split(RegExp(r'[,，\s]+')))
        int.tryParse(number) ?? 0,
    };
  }

  void _confirm() {
    final previous = _selection;
    if (previous == null || !widget.allowed()) return;
    try {
      final links = {
        for (final field in _dependencies.entries)
          field.key: _parseDependencies(field.value.text),
      };
      final retained = <int, Set<int>>{};
      if (previous.repairOf != null) {
        for (final item in links.entries) {
          final kept = item.value
              .where((prior) => !previous.contains(prior))
              .toSet();
          if (kept.isEmpty) continue;
          if (kept.any(
            (prior) => !widget.reading!.canUseAdoptedChapter(prior, item.key),
          )) {
            throw FormatException('第 ${item.key} 章的沿用依赖须有可读的前文采用稿');
          }
          item.value.removeAll(kept);
          retained[item.key] = kept.difference(
            (_adoptedChapters ?? const <int>[]).toSet(),
          );
        }
      }
      final scope = BookWorkStageScope(
        range: previous.range,
        dependencies: links,
        budget: previous.budget,
        instructions: BookWorkStageInstructions(
          stage: previous.instructions.stage,
          chapters: {
            for (final field in _chapterGoals.entries)
              field.key: field.value.text,
          },
        ),
        adoptedChapters: _adoptedChapters ?? const [],
        previousStage: _previousStage,
        targets: previous.targets,
        retainedDependencies: retained,
        repairOf: previous.repairOf,
        allowOmittedRepairFacts: _allowOmittedRepairFacts,
      );
      scope.validate(_window, widget.limit);
      Navigator.pop(context, (scope: scope, prompt: _prompt));
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  void _disposeDependencies() {
    for (final controller in _dependencies.values) {
      controller.dispose();
    }
    _dependencies.clear();
  }

  @override
  void dispose() {
    for (final controller in [
      _first,
      _last,
      _facts,
      _requests,
      _characters,
      _instructions,
      ..._chapterGoals.values,
    ]) {
      controller.dispose();
    }
    _disposeDependencies();
    super.dispose();
  }

  Widget _field(TextEditingController controller, String label) => TextField(
    controller: controller,
    keyboardType: TextInputType.number,
    decoration: InputDecoration(labelText: label),
  );

  List<Widget> _instructionFields() => [
    DropdownButtonFormField<BookRewriteWorkflow>(
      initialValue: _workflow,
      decoration: const InputDecoration(labelText: '阶段改写工作流'),
      isExpanded: true,
      items: [
        for (final workflow in BookRewriteWorkflow.values)
          DropdownMenuItem(value: workflow, child: Text(workflow.label)),
      ],
      onChanged: (workflow) {
        if (workflow == null) return;
        _workflow = workflow;
        if (workflow != BookRewriteWorkflow.custom) {
          _instructions.text = workflow.instruction;
        }
      },
    ),
    TextField(
      controller: _instructions,
      minLines: 2,
      maxLines: 5,
      maxLength: BookWorkStageInstructions.maxStageLength,
      decoration: const InputDecoration(
        labelText: '直接描述本阶段怎么改',
        helperText: '随本次任务保存，用于本阶段各章',
      ),
    ),
  ];

  List<Widget> _rangeFields() => [
    Text('${widget.outline.subject} · 第 ${_window.first}–${_window.last} 章'),
    if (_completedOutline) const Text('此范围没有可续写的未采用章。如需重写，请填写起止章。'),
    if (widget.repair case final repair?) ...[
      Text('重写${repair.seed.chapterLabel}'),
      if (repair.kept.isNotEmpty) Text('保留第 ${repair.kept.join('、')} 章的当前版本'),
    ] else ...[
      const Text('每次选 1–12 个已保留底本的章节。扩大设定范围会查阅所选章节之前的依据。'),
      Row(
        children: [
          Expanded(child: _field(_first, '生成起始章')),
          const SizedBox(width: 16),
          Expanded(child: _field(_last, '生成结束章')),
        ],
      ),
    ],
    _field(_facts, '查阅设定起始章'),
    ..._instructionFields(),
    if (widget.loadPrompts case final load?)
      BookRewritePromptPicker(
        load: load,
        selection: _prompt,
        onChanged: (value) => _prompt = value,
      ),
    _field(_requests, '本次请求次数上限'),
    _field(_characters, '本次请求字符上限'),
    const Text('费用未知。应用同时按本次上限和模型今日上限核对用量。'),
  ];

  List<Widget> _dependencyFields() => [
    if (widget.repair?.stage.changedFacts == true)
      CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('已核对，可省略未纳入请求的变更设定'),
        subtitle: const Text('适用于已废止的设定，或本次明确不采用的设定。'),
        value: _allowOmittedRepairFacts,
        onChanged: (value) =>
            setState(() => _allowOmittedRepairFacts = value == true),
      ),
    if (widget.repair?.previousStageNeedsReview == true &&
        _previousStage == null)
      const Text('原任务的阶段汇总已待重审。可从最新采用记录选择可用的汇总。'),
    if (widget.reading case final reading?)
      BookWorkStageHistoryEntry(
        reading: reading,
        before: _selection!.range.first,
        selected: _previousStage,
        onChanged: (revision) => setState(() => _previousStage = revision),
        allowed: widget.allowed,
        changes: widget.changes,
      ),
    if (widget.reading case final reading?)
      BookRewriteAdoptedChapters(
        reading: reading,
        through: _selection!.range.first,
        selected: _adoptedChapters ?? const [],
        onChanged: (numbers) => setState(() => _adoptedChapters = numbers),
        allowed: widget.allowed,
        changes: widget.changes,
      ),
    Text(
      widget.repair == null
          ? '填写本次范围中更早的章序号，多个章用逗号分隔。留空表示独立生成。'
          : '填写所用的前文章序号。待重写章使用本次新稿，已有采用章使用当前版本。',
    ),
    for (final field in _dependencies.entries)
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: TextField(
          controller: field.value,
          enabled:
              widget.repair != null || field.key != _selection!.range.first,
          decoration: InputDecoration(
            labelText: '第 ${field.key} 章依赖',
            helperText: widget.catalog[field.key - 1].title,
          ),
        ),
      ),
    ExpansionTile(
      title: const Text('逐章写作目标'),
      subtitle: const Text('每个目标只用于对应章节的请求'),
      tilePadding: EdgeInsets.zero,
      children: [
        for (final number in _selection!.numbers)
          TextField(
            controller: _chapterGoals[number],
            minLines: 1,
            maxLines: 4,
            maxLength: BookWorkStageInstructions.maxChapterLength,
            decoration: InputDecoration(labelText: '第 $number 章写作目标'),
          ),
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_selection == null ? '选择阶段范围与用量' : '核对章节依赖'),
    scrollable: true,
    content: SizedBox(
      width: 520,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...(_selection == null ? _rangeFields() : _dependencyFields()),
          if (_error case final message?) Text(message),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      if (_selection != null)
        TextButton(
          onPressed: () => setState(() {
            _selection = null;
            _error = null;
          }),
          child: const Text('返回范围'),
        ),
      FilledButton(
        onPressed: _selection == null ? _setRange : _confirm,
        child: Text(_selection == null ? '下一步核对依赖' : '确认范围与依赖'),
      ),
    ],
  );
}

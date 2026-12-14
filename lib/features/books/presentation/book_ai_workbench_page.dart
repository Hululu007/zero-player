import 'package:flutter/material.dart';

import '../application/book_reading_assistant.dart';
import '../application/book_work_reading.dart';
import '../domain/book_prompt_template.dart';
import 'book_rewrite_adopted_chapters.dart';
import 'book_rewrite_prompt_picker.dart';
import 'book_rewrite_workflow.dart';
import 'book_work_stage_history_dialog.dart';

enum BookAiAction {
  rewrite,
  chapterWriting,
  question,
  crossChapterQuestion,
  searchQuestion,
  branches,
  continuity,
  writing,
  repairStage,
}

typedef BookAiRewrite = ({
  String instruction,
  bool wholeChapter,
  List<int> adoptedChapters,
  bool continueToNext,
  BookPromptOverride? prompt,
});

typedef BookAiCommand = ({
  BookAiAction action,
  BookAiRewrite? rewrite,
  bool wholeChapter,
  String? stage,
});

final class BookAiWorkbenchPage extends StatefulWidget {
  const BookAiWorkbenchPage({
    super.key,
    required this.chapter,
    required this.edition,
    required this.reading,
    required this.chapterNumber,
    required this.wholeChapterAvailable,
    required this.hasNext,
    required this.allowed,
    required this.accessChanges,
    required this.canGenerate,
    required this.canAsk,
    required this.canAskAcrossChapters,
    required this.openPrompts,
    this.openModels,
    required this.canPlanWriting,
    this.loadRewritePrompts,
    this.continuing = false,
  });

  final String chapter, edition;
  final BookWorkReading? reading;
  final int chapterNumber;
  final bool wholeChapterAvailable, hasNext;
  final bool canGenerate,
      canAsk,
      canAskAcrossChapters,
      canPlanWriting,
      continuing;
  final Future<void> Function() openPrompts;
  final Future<void> Function()? openModels;
  final bool Function() allowed;
  final Listenable accessChanges;
  final Future<List<BookPromptTemplate>> Function()? loadRewritePrompts;

  @override
  State<BookAiWorkbenchPage> createState() => _BookAiWorkbenchPageState();
}

final class _BookAiWorkbenchPageState extends State<BookAiWorkbenchPage>
    with SingleTickerProviderStateMixin {
  late final _tabs = TabController(length: 4, vsync: this);
  late BookRewriteWorkflow _workflow = widget.continuing
      ? BookRewriteWorkflow.continuation
      : BookRewriteWorkflow.custom;
  late final _instruction = TextEditingController(text: _workflow.instruction);
  final _drafts = <BookRewriteWorkflow, TextEditingValue>{};
  bool? _rewriteScope;
  bool? _questionScope;

  // 沿用已有范围，直到读者为两种用途分别作出选择。
  bool get _rewriteWholeChapter =>
      _rewriteScope ?? _questionScope ?? widget.wholeChapterAvailable;
  bool get _questionWholeChapter =>
      _questionScope ?? _rewriteScope ?? widget.wholeChapterAvailable;

  late List<int> _adoptedChapters =
      widget.reading
          ?.adoptedChaptersBefore(widget.chapterNumber)
          .take(1)
          .toList() ??
      const [];
  late bool _continueToNext = widget.continuing && widget.hasNext;
  BookPromptOverride? _prompt;
  int _promptGeneration = 0;

  Future<void> _configure(
    Future<void> Function() open, {
    bool prompts = false,
  }) async {
    if (!widget.allowed()) return;
    FocusScope.of(context).unfocus();
    await open();
    if (prompts && mounted && widget.allowed()) {
      setState(() => _promptGeneration++);
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    _instruction.dispose();
    super.dispose();
  }

  void _open(BookAiAction action, {String? stage}) {
    if (!widget.allowed()) return;
    final wholeChapter = action == BookAiAction.question
        ? _questionWholeChapter
        : _rewriteWholeChapter;
    Navigator.pop<BookAiCommand>(context, (
      action: action,
      rewrite: action == BookAiAction.rewrite
          ? (
              instruction: _instruction.text.trim(),
              wholeChapter: wholeChapter,
              adoptedChapters: _adoptedChapters,
              continueToNext: _continueToNext,
              prompt: _prompt,
            )
          : null,
      wholeChapter: wholeChapter,
      stage: stage,
    ));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.accessChanges,
    builder: (context, _) => widget.allowed()
        ? _buildWorkbench(context)
        : Scaffold(
            appBar: AppBar(title: const Text('AI 工作台')),
            body: const Center(child: Text('当前章节的阅读权限已变化')),
          ),
  );

  Widget _buildWorkbench(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('AI 工作台'),
      actions: [
        if (widget.openModels case final open?)
          IconButton(
            tooltip: '本书模型用途',
            onPressed: () => _configure(open),
            icon: const Icon(Icons.tune),
          ),
      ],
      bottom: TabBar(
        controller: _tabs,
        tabs: const [
          Tab(text: '改写'),
          Tab(text: '问答'),
          Tab(text: '分支'),
          Tab(text: '提示词'),
        ],
      ),
    ),
    body: SafeArea(
      child: TabBarView(
        controller: _tabs,
        children: [
          _pane(_rewrite(context)),
          _pane(_question()),
          _pane(_branches()),
          _pane([
            ListTile(
              leading: const Icon(Icons.description_outlined),
              title: const Text('改写提示词和历史版本'),
              onTap: () => _configure(widget.openPrompts, prompts: true),
            ),
          ]),
        ],
      ),
    ),
  );

  Widget _pane(List<Widget> children) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(widget.chapter, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(widget.edition),
          const SizedBox(height: 20),
          ...children,
        ],
      ),
    ),
  );

  List<Widget> _rewrite(BuildContext context) => [
    if (widget.reading == null && widget.canGenerate)
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: () => _open(BookAiAction.chapterWriting),
          icon: const Icon(Icons.post_add),
          label: const Text('AI 续写与补章'),
        ),
      ),
    if (widget.canPlanWriting)
      Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          onPressed: () => _open(BookAiAction.writing),
          icon: const Icon(Icons.account_tree_outlined),
          label: const Text('多章写作'),
        ),
      ),
    DropdownButtonFormField<BookRewriteWorkflow>(
      initialValue: _workflow,
      decoration: const InputDecoration(labelText: '改写工作流'),
      isExpanded: true,
      items: [
        for (final workflow in BookRewriteWorkflow.values)
          if (workflow != BookRewriteWorkflow.continuation ||
              widget.reading != null)
            DropdownMenuItem(value: workflow, child: Text(workflow.label)),
      ],
      onChanged: (value) {
        if (value == null || value == _workflow) return;
        setState(() {
          _drafts[_workflow] = _instruction.value.copyWith(
            composing: TextRange.empty,
          );
          _workflow = value;
          _instruction.value =
              _drafts[value] ?? TextEditingValue(text: value.instruction);
        });
      },
    ),
    const SizedBox(height: 16),
    TextField(
      controller: _instruction,
      minLines: 3,
      maxLines: 7,
      maxLength: BookReadingAssistant.maxInputLength,
      onChanged: (_) => setState(() {}),
      decoration: const InputDecoration(
        labelText: '直接描述你想怎么改',
        alignLabelWithHint: true,
        border: OutlineInputBorder(),
      ),
    ),
    _scope(_rewriteWholeChapter, (whole) => _rewriteScope = whole),
    if (widget.loadRewritePrompts case final load?)
      BookRewritePromptPicker(
        key: ValueKey(_promptGeneration),
        load: load,
        selection: _prompt,
        onChanged: (value) => _prompt = value,
      ),
    if (widget.reading case final reading?)
      BookRewriteAdoptedChapters(
        reading: reading,
        through: widget.chapterNumber,
        selected: _adoptedChapters,
        onChanged: (chapters) => setState(() => _adoptedChapters = chapters),
        allowed: widget.allowed,
        changes: widget.accessChanges,
      ),
    if (widget.hasNext)
      SwitchListTile(
        title: const Text('采用后在同一分支继续下一章'),
        value: _continueToNext,
        onChanged: (enabled) => setState(() => _continueToNext = enabled),
      ),
    if (!widget.canGenerate)
      Text('请先绑定可用的改写模型', style: Theme.of(context).textTheme.bodySmall),
    const SizedBox(height: 12),
    Align(
      alignment: Alignment.centerLeft,
      child: FilledButton.icon(
        onPressed: widget.canGenerate && _instruction.text.trim().isNotEmpty
            ? () => _open(BookAiAction.rewrite)
            : null,
        icon: const Icon(Icons.auto_fix_high),
        label: const Text('生成改写'),
      ),
    ),
  ];

  List<Widget> _question() => [
    _scope(_questionWholeChapter, (whole) => _questionScope = whole),
    const SizedBox(height: 12),
    Wrap(
      spacing: 10,
      runSpacing: 8,
      children: [
        FilledButton.icon(
          onPressed: widget.canAsk ? () => _open(BookAiAction.question) : null,
          icon: const Icon(Icons.question_answer_outlined),
          label: const Text('打开问答'),
        ),
        if (widget.canAskAcrossChapters)
          OutlinedButton.icon(
            onPressed: () => _open(BookAiAction.crossChapterQuestion),
            icon: const Icon(Icons.library_books_outlined),
            label: const Text('跨章问答'),
          ),
        if (widget.canAsk)
          OutlinedButton.icon(
            onPressed: () => _open(BookAiAction.searchQuestion),
            icon: const Icon(Icons.manage_search),
            label: const Text('检索正文问答'),
          ),
      ],
    ),
  ];

  List<Widget> _branches() => [
    ListTile(
      leading: const Icon(Icons.alt_route),
      title: const Text('管理与切换分支'),
      onTap: () => _open(BookAiAction.branches),
    ),
    if (widget.reading != null)
      ListTile(
        leading: const Icon(Icons.account_tree_outlined),
        title: const Text('设定与提纲'),
        onTap: () => _open(BookAiAction.continuity),
      ),
    if (widget.reading case final reading?)
      BookWorkStageHistoryEntry(
        reading: reading,
        before: widget.chapterNumber + 1,
        allowed: widget.allowed,
        changes: widget.accessChanges,
        onRepair: widget.canPlanWriting && reading.canEditStory
            ? (revision) => _open(BookAiAction.repairStage, stage: revision)
            : null,
      ),
  ];

  Widget _scope(bool wholeChapter, ValueChanged<bool> select) => Wrap(
    spacing: 8,
    children: [
      ChoiceChip(
        label: const Text('本章正文'),
        selected: wholeChapter,
        onSelected: widget.wholeChapterAvailable
            ? (_) => setState(() => select(true))
            : null,
      ),
      ChoiceChip(
        label: const Text('当前位置'),
        selected: !wholeChapter,
        onSelected: (_) => setState(() => select(false)),
      ),
    ],
  );
}

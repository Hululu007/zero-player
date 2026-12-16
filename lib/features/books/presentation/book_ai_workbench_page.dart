import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_reading_assistant.dart';
import '../application/book_work_reading.dart';
import '../domain/book_prompt_template.dart';
import '../domain/book_work_trial_direction.dart';
import '../domain/reading_mark.dart';
import 'book_rewrite_adopted_chapters.dart';
import 'book_rewrite_guide.dart';
import 'book_rewrite_prompt_picker.dart';
import 'book_rewrite_scope.dart';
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
  bool local,
  ReadingRange range,
  List<int> adoptedChapters,
  bool continueToNext,
  BookPromptOverride? prompt,
});

typedef BookRewriteAdvisor =
    Future<List<BookWorkTrialDirection>?> Function(
      BuildContext context,
      BookAiRewrite rewrite,
      CancellationToken token,
    );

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
    required this.text,
    required this.bodyStart,
    required this.position,
    required this.localGuidance,
    this.advise,
    this.sharingChanges,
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
  final String text;
  final int bodyStart, position;
  final bool localGuidance;
  final BookRewriteAdvisor? advise;
  final Listenable? sharingChanges;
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
  final _editFocus = FocusNode();
  final _choicesHeading = GlobalKey();
  final _drafts = <BookRewriteWorkflow, TextEditingValue>{};
  final _guide = BookRewriteGuide();
  late bool _local = !widget.canPlanWriting;
  ReadingRange? _picked;
  late final _here = _currentPassage();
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

  ReadingRange _currentPassage() {
    var current = (start: widget.bodyStart, end: widget.bodyStart);
    for (final range in bookRewritePassages(widget.text, widget.bodyStart)) {
      current = range;
      if (range.end > widget.position) break;
    }
    return current;
  }

  ReadingRange get _range =>
      _picked ??
      (_rewriteWholeChapter
          ? (start: widget.bodyStart, end: widget.text.length)
          : _here);

  String get _request => _guide.compose(_instruction.text);
  bool get _canRewrite =>
      widget.canGenerate &&
      !_guide.busy &&
      _range.end > _range.start &&
      _range.end - _range.start <= BookReadingAssistant.maxQuoteLength &&
      _request.length <= BookReadingAssistant.maxInputLength;

  BookAiRewrite _rewriteCommand({bool suggest = false}) => (
    instruction: suggest ? _guide.question(_instruction.text) : _request,
    wholeChapter: _rewriteWholeChapter,
    range: _range,
    local: _local,
    adoptedChapters: _adoptedChapters,
    continueToNext: _continueToNext,
    prompt: _prompt,
  );

  Future<void> _suggest() async {
    final advise = widget.advise;
    if (advise == null || !widget.allowed() || !_canRewrite) return;
    FocusScope.of(context).unfocus();
    _rewriteScope ??= _rewriteWholeChapter;
    final command = _rewriteCommand(suggest: true);
    final previous = _guide.options;
    await _guide.suggest((token) => advise(context, command, token));
    if (!mounted || identical(previous, _guide.options)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final heading = _choicesHeading.currentContext;
      if (!mounted || _tabs.index != 0 || heading == null) return;
      Scrollable.ensureVisible(
        heading,
        alignment: .12,
        duration: const Duration(milliseconds: 180),
      );
    });
  }

  Future<void> _chooseRange() async {
    if (!widget.allowed() || _guide.busy) return;
    FocusScope.of(context).unfocus();
    final picked = await chooseBookRewriteRange(
      context,
      text: widget.text,
      bodyStart: widget.bodyStart,
      initial: _picked ?? _here,
      allowed: widget.allowed,
      accessChanges: widget.accessChanges,
    );
    if (!mounted || !widget.allowed() || picked == null || picked == _picked) {
      return;
    }
    _picked = picked;
    _rewriteScope = false;
    _guide.reset();
  }

  @override
  void initState() {
    super.initState();
    _guide.addListener(_refresh);
    widget.sharingChanges?.addListener(_sharingChanged);
    widget.accessChanges.addListener(_guide.reset);
  }

  void _refresh() => setState(() {});

  void _sharingChanged() {
    if (!_local && _guide.options.isNotEmpty) _guide.reset();
  }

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
    widget.accessChanges.removeListener(_guide.reset);
    widget.sharingChanges?.removeListener(_sharingChanged);
    _guide.removeListener(_refresh);
    _guide.dispose();
    _tabs.dispose();
    _editFocus.dispose();
    _instruction.dispose();
    super.dispose();
  }

  void _open(BookAiAction action, {String? stage}) {
    if (!widget.allowed() || _guide.busy) return;
    if (action == BookAiAction.rewrite && (!_canRewrite || _request.isEmpty)) {
      return;
    }
    final wholeChapter = action == BookAiAction.question
        ? _questionWholeChapter
        : _rewriteWholeChapter;
    Navigator.pop<BookAiCommand>(context, (
      action: action,
      rewrite: action == BookAiAction.rewrite ? _rewriteCommand() : null,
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
          _rewritePane(context),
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

  Widget _rewritePane(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 1200),
      child: LayoutBuilder(
        builder: (context, size) {
          final wide = size.maxWidth >= 920 && size.maxHeight >= 420;
          final form = ListView(
            padding: EdgeInsets.all(wide ? 24 : 16),
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!wide) _chapterHeading(),
                  _scope(_rewriteWholeChapter, (whole) {
                    if (_picked != null || whole != _rewriteWholeChapter) {
                      _guide.reset();
                    }
                    _picked = null;
                    _rewriteScope = whole;
                  }, rewrite: true),
                  if (!wide) _sourcePreview(wide: false),
                  const SizedBox(height: 12),
                  ..._rewrite(context),
                ],
              ),
            ],
          );
          if (!wide) return form;
          return Row(
            children: [
              Expanded(
                flex: 5,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 24, 8, 24),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _chapterHeading(),
                      const SizedBox(height: 12),
                      Expanded(child: _sourcePreview(wide: true)),
                    ],
                  ),
                ),
              ),
              Expanded(flex: 6, child: form),
            ],
          );
        },
      ),
    ),
  );

  Widget _chapterHeading() => Wrap(
    spacing: 12,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.chapter,
            style: Theme.of(context).textTheme.titleMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          Text(
            widget.edition,
            style: Theme.of(context).textTheme.bodySmall,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
      if (widget.reading == null && widget.canGenerate)
        TextButton(
          onPressed: _guide.busy
              ? null
              : () => _open(BookAiAction.chapterWriting),
          child: const Text('AI 续写与补章'),
        ),
      if (widget.canPlanWriting)
        TextButton(
          onPressed: _guide.busy ? null : () => _open(BookAiAction.writing),
          child: const Text('多章写作'),
        ),
    ],
  );

  Widget _sourcePreview({required bool wide}) {
    final theme = Theme.of(context);
    final range = _range;
    final quote = widget.text.substring(range.start, range.end);
    final label = _rewriteWholeChapter ? '本章' : '仅选中部分';
    final heading = Text(
      '$label · ${quote.length} 字',
      style: theme.textTheme.labelLarge,
    );
    final body = SingleChildScrollView(
      key: ValueKey(range),
      primary: false,
      child: SelectableText(
        quote,
        style: theme.textTheme.bodyLarge?.copyWith(height: 1.7),
      ),
    );
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: BorderRadius.circular(16),
      child: wide
          ? Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  heading,
                  const Divider(height: 28),
                  Expanded(child: body),
                ],
              ),
            )
          : ExpansionTile(
              title: heading,
              subtitle: Text(
                quote,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 260),
                  child: body,
                ),
              ],
            ),
    );
  }

  List<Widget> _rewrite(BuildContext context) => [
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
      onChanged: _guide.busy
          ? null
          : (value) {
              if (value == null || value == _workflow) return;
              _drafts[_workflow] = _instruction.value.copyWith(
                composing: TextRange.empty,
              );
              _workflow = value;
              _instruction.value =
                  _drafts[value] ?? TextEditingValue(text: value.instruction);
              _guide.reset();
            },
    ),
    const SizedBox(height: 12),
    TextField(
      controller: _instruction,
      focusNode: _editFocus,
      enabled: !_guide.busy,
      minLines: 3,
      maxLines: 7,
      maxLength: BookReadingAssistant.maxInputLength,
      onChanged: (_) => setState(() {}),
      decoration: const InputDecoration(
        labelText: '直接描述你想怎么改',
        hintText: '例如让她发现信里藏着的线索，但先不揭穿。也可以先让 AI 提建议。',
        alignLabelWithHint: true,
        border: OutlineInputBorder(),
      ),
    ),
    if (widget.advise != null) ..._suggestions(context),
    if (widget.canGenerate) ...[
      const SizedBox(height: 14),
      Text('希望这段怎么收尾？', style: Theme.of(context).textTheme.titleSmall),
      Wrap(
        spacing: 8,
        children: [
          for (final ending in BookRewriteEnding.values)
            ChoiceChip(
              label: Text(ending.label),
              selected: _guide.ending == ending,
              onSelected: _guide.busy
                  ? null
                  : (_) => _guide.chooseEnding(ending),
            ),
        ],
      ),
    ],
    if (_guide.hasChoices) ...[
      const SizedBox(height: 8),
      Text('本次改写要求', style: Theme.of(context).textTheme.titleSmall),
      const SizedBox(height: 6),
      Text(_request),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton.icon(
          onPressed: _guide.busy
              ? null
              : () {
                  final request = _request;
                  _instruction.value = TextEditingValue(
                    text: request,
                    selection: TextSelection.collapsed(offset: request.length),
                  );
                  _guide.reset();
                  _editFocus.requestFocus();
                },
          label: const Text('放入输入框继续编辑'),
          icon: const Icon(Icons.edit_outlined, size: 18),
        ),
      ),
    ],
    if (_request.length > BookReadingAssistant.maxInputLength)
      Text(
        '合并后的要求超过 ${BookReadingAssistant.maxInputLength} 字，请缩短后再生成',
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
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
        onChanged: (chapters) {
          _adoptedChapters = chapters;
          _guide.reset();
        },
        allowed: widget.allowed,
        changes: widget.accessChanges,
      ),
    if (widget.hasNext)
      SwitchListTile(
        title: const Text('采用后在同一分支继续下一章'),
        subtitle: const Text('开启后会打开下一章的改写工作台。只想在后文出现矛盾时修正，可在「本章衔接」里开启随读修正。'),
        value: _continueToNext,
        onChanged: (enabled) => setState(() => _continueToNext = enabled),
      ),
    if (!widget.canGenerate)
      Text('请先绑定可用的改写模型', style: Theme.of(context).textTheme.bodySmall),
    const SizedBox(height: 12),
    Align(
      alignment: Alignment.centerLeft,
      child: FilledButton.icon(
        onPressed: _canRewrite && _request.isNotEmpty
            ? () => _open(BookAiAction.rewrite)
            : null,
        icon: const Icon(Icons.auto_fix_high),
        label: const Text('生成改写'),
      ),
    ),
  ];

  List<Widget> _suggestions(BuildContext context) => [
    Wrap(
      spacing: 12,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        FilledButton.tonalIcon(
          onPressed: _guide.busy
              ? _guide.cancel
              : _canRewrite
              ? _suggest
              : null,
          icon: Icon(_guide.busy ? Icons.stop : Icons.auto_awesome_outlined),
          label: Text(_guide.busy ? '停止分析' : '让 AI 读一读'),
        ),
        if (widget.localGuidance && widget.canPlanWriting)
          FilterChip(
            label: const Text('使用本机助手'),
            selected: _local,
            onSelected: _guide.busy
                ? null
                : (local) {
                    _local = local;
                    _guide.reset();
                  },
          ),
      ],
    ),
    const SizedBox(height: 6),
    if (_guide.busy)
      const LinearProgressIndicator()
    else if (_guide.error case final error?)
      Text(error, style: TextStyle(color: Theme.of(context).colorScheme.error))
    else if (_guide.options.isEmpty)
      Text(
        '先从选定的正文中找改写点。选好方向后，再由你确认生成草稿。',
        style: Theme.of(context).textTheme.bodySmall,
      ),
    if (_guide.options.isNotEmpty) ...[
      const SizedBox(height: 12),
      Text(
        '更喜欢哪一种变化？',
        key: _choicesHeading,
        style: Theme.of(context).textTheme.titleSmall,
      ),
      for (final option in _guide.options)
        ListTile(
          title: Text(option.title),
          subtitle: Text(option.impact),
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          selectedTileColor: Theme.of(context).colorScheme.secondaryContainer,
          selected: _guide.selected == option,
          leading: Icon(
            _guide.selected == option
                ? Icons.radio_button_checked
                : Icons.radio_button_unchecked,
          ),
          onTap: _guide.busy ? null : () => _guide.choose(option),
        ),
    ],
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
      subtitle: const Text('查看剧情时间线，选择章节合并到当前分支'),
      onTap: () => _open(BookAiAction.branches),
    ),
    if (widget.reading != null)
      ListTile(
        leading: const Icon(Icons.account_tree_outlined),
        title: const Text('设定与提纲'),
        subtitle: const Text('在「本章衔接」里开启随读修正'),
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

  Widget _scope(
    bool wholeChapter,
    ValueChanged<bool> select, {
    bool rewrite = false,
  }) => Wrap(
    spacing: 8,
    children: [
      ChoiceChip(
        label: const Text('本章正文'),
        selected: wholeChapter,
        onSelected: widget.wholeChapterAvailable && !_guide.busy
            ? (_) => setState(() => select(true))
            : null,
      ),
      ChoiceChip(
        label: const Text('当前位置'),
        selected: !wholeChapter && (!rewrite || _picked == null),
        onSelected: _guide.busy ? null : (_) => setState(() => select(false)),
      ),
      if (rewrite)
        ChoiceChip(
          label: const Text('选段改写'),
          selected: _picked != null,
          onSelected: _guide.busy ? null : (_) => _chooseRange(),
        ),
    ],
  );
}

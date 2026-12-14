import 'package:flutter/material.dart';

import '../domain/book_question_answer.dart';

Future<List<int>?> chooseBookQuestionChapters(
  BuildContext context, {
  required Map<int, String> chapters,
  required int current,
  required bool Function() allowed,
  required Listenable changes,
}) => showDialog<List<int>>(
  context: context,
  builder: (_) => ListenableBuilder(
    listenable: changes,
    builder: (dialogContext, _) => allowed()
        ? _QuestionChapters(chapters, current, allowed)
        : AlertDialog(
            content: const Text('当前章节的阅读权限已变化'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('关闭'),
              ),
            ],
          ),
  ),
);

final class _QuestionChapters extends StatefulWidget {
  const _QuestionChapters(this.chapters, this.current, this.allowed);

  final Map<int, String> chapters;
  final int current;
  final bool Function() allowed;

  @override
  State<_QuestionChapters> createState() => _QuestionChaptersState();
}

final class _QuestionChaptersState extends State<_QuestionChapters> {
  final _query = TextEditingController();
  late final _selected = <int>{
    if (widget.chapters.containsKey(widget.current)) widget.current,
  };
  late List<int> _visible = widget.chapters.keys.toList(growable: false);

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _search(String query) {
    final text = query.trim().toLowerCase();
    final number = int.tryParse(text);
    setState(() {
      _visible = [
        for (final chapter in widget.chapters.entries)
          if (number == chapter.key ||
              chapter.value.toLowerCase().contains(text))
            chapter.key,
      ];
    });
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    const title = Text('选择问答章节');
    final actions = _actions(context);
    if (screen.width < 480 || screen.height - keyboard < 400) {
      return Dialog.fullscreen(
        child: Scaffold(
          appBar: AppBar(title: title, automaticallyImplyLeading: false),
          body: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _chapterList(),
          ),
          bottomNavigationBar: SafeArea(
            minimum: const EdgeInsets.all(8),
            child: OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 8,
              children: actions,
            ),
          ),
        ),
      );
    }
    return AlertDialog(
      title: title,
      content: SizedBox(
        width: 500,
        height: (screen.height * .49).clamp(120.0, 420.0),
        child: _chapterList(),
      ),
      actions: actions,
    );
  }

  Widget _chapterList() => ListView.builder(
    itemCount: 1 + (_visible.isEmpty ? 1 : _visible.length),
    itemBuilder: (_, index) {
      if (index == 0) return _scopeHeader();
      if (_visible.isEmpty) return const Text('没有符合条件的离线章节');
      return _chapterTile(_visible[index - 1]);
    },
  );

  List<Widget> _actions(BuildContext context) => [
    TextButton(
      onPressed: () => Navigator.pop(context),
      child: const Text('取消'),
    ),
    FilledButton(
      onPressed: _selected.length < 2
          ? null
          : () {
              if (!widget.allowed()) return;
              Navigator.pop(context, _selected.toList()..sort());
            },
      child: const Text('核对问答范围'),
    ),
  ];

  Widget _scopeHeader() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        controller: _query,
        decoration: const InputDecoration(labelText: '查找章号或标题'),
        onChanged: _search,
      ),
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Text(
          '每章最多取开头 ${BookQuestionScope.maxChapterLength} 个 UTF-16 单元。发送前可核对离线片段。',
        ),
      ),
      Text(
        _selected.isEmpty
            ? '请选择 2–4 章'
            : '已选 ${_selected.length} 章 · 章号 ${(_selected.toList()..sort()).join('、')}',
      ),
    ],
  );

  Widget _chapterTile(int number) {
    final selected = _selected.contains(number);
    return CheckboxListTile(
      value: selected,
      title: Text(widget.chapters[number]!),
      subtitle: Text('章号 $number'),
      onChanged: !selected && _selected.length >= BookQuestionScope.maxChapters
          ? null
          : (checked) => setState(() {
              if (checked == true) {
                _selected.add(number);
              } else {
                _selected.remove(number);
              }
            }),
    );
  }
}

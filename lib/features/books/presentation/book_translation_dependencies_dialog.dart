import 'package:flutter/material.dart';

import '../domain/book.dart';
import '../domain/book_translation_dependencies.dart';

Future<BookTranslationDependencies?> showBookTranslationDependencies(
  BuildContext context, {
  required List<BookChapter> chapters,
  required BookTranslationDependencies initial,
  required bool readOnly,
  required Listenable changes,
  required bool Function() allowed,
  required bool Function(BookChapter) chapterAllowed,
}) => showDialog<BookTranslationDependencies>(
  context: context,
  builder: (_) => ListenableBuilder(
    listenable: changes,
    builder: (context, _) {
      if (!allowed()) {
        final route = ModalRoute.of(context);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route != null && route.isActive) {
            route.navigator?.removeRoute(route);
          }
        });
        return const SizedBox.shrink();
      }
      return _TranslationDependenciesDialog(
        chapters: chapters,
        initial: initial,
        readOnly: readOnly,
        allowed: allowed,
        chapterAllowed: chapterAllowed,
      );
    },
  ),
);

final class _TranslationDependenciesDialog extends StatefulWidget {
  const _TranslationDependenciesDialog({
    required this.chapters,
    required this.initial,
    required this.readOnly,
    required this.allowed,
    required this.chapterAllowed,
  });

  final List<BookChapter> chapters;
  final BookTranslationDependencies initial;
  final bool readOnly;
  final bool Function() allowed;
  final bool Function(BookChapter) chapterAllowed;

  @override
  State<_TranslationDependenciesDialog> createState() =>
      _TranslationDependenciesState();
}

final class _TranslationDependenciesState
    extends State<_TranslationDependenciesDialog> {
  final _search = TextEditingController();
  late final _chapters = [
    for (final chapter in widget.chapters) (chapter: chapter, id: chapter.id),
  ];
  late final _selection = {
    for (final entry in widget.initial.chapters.entries)
      entry.key: entry.value.toSet(),
  };
  int? _targetIndex;

  void _selectTarget(int? index) {
    setState(() {
      _targetIndex = index;
      _search.clear();
    });
  }

  void _toggle(String chapter, String source, bool selected) {
    setState(() {
      if (selected) {
        (_selection[chapter] ??= {}).add(source);
      } else {
        final linked = _selection[chapter];
        linked?.remove(source);
        if (linked?.isEmpty == true) _selection.remove(chapter);
      }
    });
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final target = _targetIndex;
    final item = target == null ? null : _chapters[target];
    final query = _search.text.trim().toLowerCase();
    final items = [
      for (final (index, chapter) in _chapters.indexed)
        if ((target == null
                ? index > 0 &&
                      (!widget.readOnly || _selection.containsKey(chapter.id))
                : index < target &&
                      (!widget.readOnly ||
                          _selection[item!.id]?.contains(chapter.id) ==
                              true)) &&
            chapter.chapter.title.toLowerCase().contains(query) &&
            widget.chapterAllowed(chapter.chapter))
          index,
    ];
    return AlertDialog(
      title: Text(
        item == null || !widget.chapterAllowed(item.chapter)
            ? '前章摘要'
            : item.chapter.title,
      ),
      content: SizedBox(
        width: 520,
        height: (MediaQuery.sizeOf(context).height * .46).clamp(130, 420),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.readOnly
                  ? '此任务沿用已保存的前章关联。'
                  : target == null
                  ? '选择需要承接前文的章节。'
                  : '勾选本章可参考的前章。摘要从离线原文摘录。',
            ),
            TextField(
              controller: _search,
              decoration: const InputDecoration(labelText: '搜索章节'),
              onChanged: (_) => setState(() {}),
            ),
            Expanded(
              child: items.isEmpty
                  ? Center(child: Text(query.isEmpty ? '没有可选章节' : '没有匹配的章节'))
                  : ListView.builder(
                      key: ValueKey(target),
                      itemCount: items.length,
                      itemBuilder: (_, position) {
                        final index = items[position];
                        return _row(index, item?.id);
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        if (target != null)
          TextButton(
            onPressed: () => _selectTarget(null),
            child: const Text('选择其他章节'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(widget.readOnly ? '关闭' : '取消'),
        ),
        if (!widget.readOnly)
          FilledButton(
            onPressed: () {
              if (widget.allowed()) {
                Navigator.pop(context, BookTranslationDependencies(_selection));
              }
            },
            child: const Text('保存选择'),
          ),
      ],
    );
  }

  Widget _row(int index, String? target) {
    final (:chapter, :id) = _chapters[index];
    final title = Text(
      chapter.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    if (target != null) {
      return CheckboxListTile(
        title: title,
        value: _selection[target]?.contains(id) == true,
        onChanged: widget.readOnly
            ? null
            : (checked) => _toggle(target, id, checked == true),
      );
    }
    final count = _selection[id]?.length ?? 0;
    return ListTile(
      title: title,
      subtitle: count == 0 ? null : Text('引用 $count 章'),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _selectTarget(index),
    );
  }
}

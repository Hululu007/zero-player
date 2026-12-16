import 'package:flutter/material.dart';

import '../application/book_reading_assistant.dart';
import '../domain/book_text_version.dart';
import '../domain/reading_mark.dart';

/// Keep offsets in the displayed chapter, including the heading. The reader
/// converts these into verified source offsets before sharing or adopting.
Iterable<ReadingRange> bookRewritePassages(String text, int bodyStart) sync* {
  const limit = BookReadingAssistant.maxQuoteLength;
  var from = bodyStart;
  while (from < text.length) {
    final newline = text.indexOf('\n', from);
    var end = newline < 0 ? text.length : newline;
    if (end > from && text.codeUnitAt(end - 1) == 13) end--;
    while (from < end) {
      var to = (from + limit).clamp(from, end);
      if (!versionTextBoundary(text, to)) to--;
      if (text.substring(from, to).trim().isNotEmpty) {
        yield (start: from, end: to);
      }
      from = to;
    }
    if (newline < 0) break;
    from = newline + 1;
  }
}

Future<ReadingRange?> chooseBookRewriteRange(
  BuildContext context, {
  required String text,
  required int bodyStart,
  required ReadingRange initial,
  required bool Function() allowed,
  required Listenable accessChanges,
}) {
  final passages = bookRewritePassages(text, bodyStart).toList();
  return showDialog<ReadingRange>(
    context: context,
    builder: (dialog) => ListenableBuilder(
      listenable: accessChanges,
      builder: (context, _) => allowed()
          ? _PassagePicker(text, passages, initial)
          : AlertDialog(
              content: const Text('当前章节的阅读权限已变化'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialog),
                  child: const Text('关闭'),
                ),
              ],
            ),
    ),
  );
}

final class _PassagePicker extends StatefulWidget {
  const _PassagePicker(this.text, this.passages, this.initial);

  final String text;
  final List<ReadingRange> passages;
  final ReadingRange initial;

  @override
  State<_PassagePicker> createState() => _PassagePickerState();
}

final class _PassagePickerState extends State<_PassagePicker> {
  late int _first = widget.passages.indexWhere(
    (passage) => passage.end > widget.initial.start,
  );
  late int _last = widget.passages.lastIndexWhere(
    (passage) => passage.start < widget.initial.end,
  );
  int? _anchor;
  late final _scroll = ScrollController(
    initialScrollOffset: _first > 1 ? (_first - 1) * _rowHeight : 0,
  );
  late final _rowHeight = 28 + MediaQuery.textScalerOf(context).scale(16) * 4;

  ReadingRange? get _selection => _first < 0 || _last < _first
      ? null
      : (start: widget.passages[_first].start, end: widget.passages[_last].end);

  void _select(int index) => setState(() {
    final anchor = _anchor;
    if (anchor == null) {
      _first = _last = _anchor = index;
    } else {
      _first = index < anchor ? index : anchor;
      _last = index > anchor ? index : anchor;
      _anchor = null;
    }
  });

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selection;
    final length = selected == null ? 0 : selected.end - selected.start;
    final over = length > BookReadingAssistant.maxQuoteLength;
    final colors = Theme.of(context).colorScheme;
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      constraints: const BoxConstraints(maxWidth: 840, maxHeight: 800),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('选择改写段落', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              _anchor == null
                  ? '点一段即可改写这一段，再点另一段可选中间的所有段落。'
                  : '已选第 ${_anchor! + 1} 段。点另一段扩展范围，或直接确认。',
            ),
            const SizedBox(height: 12),
            Expanded(
              child: Scrollbar(
                controller: _scroll,
                child: ListView.builder(
                  controller: _scroll,
                  itemCount: widget.passages.length,
                  itemExtent: _rowHeight,
                  itemBuilder: (context, index) {
                    final passage = widget.passages[index];
                    final active = index >= _first && index <= _last;
                    return Material(
                      color: active
                          ? colors.primaryContainer
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        onTap: () => _select(index),
                        borderRadius: BorderRadius.circular(12),
                        child: Semantics(
                          selected: active,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Row(
                              children: [
                                Text('${index + 1}'),
                                const SizedBox(width: 14),
                                Expanded(
                                  child: Text(
                                    widget.text.substring(
                                      passage.start,
                                      passage.end,
                                    ),
                                    maxLines: 3,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (active) const Icon(Icons.check),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 8),
            if (selected != null)
              Text(
                over
                    ? '选区超过 ${BookReadingAssistant.maxQuoteLength} 字，请缩小范围'
                    : '已选 ${_last - _first + 1} 段 · $length 字',
                style: TextStyle(color: over ? colors.error : null),
              ),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: selected == null || over
                      ? null
                      : () => Navigator.pop(context, selected),
                  child: const Text('只改选中段落'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

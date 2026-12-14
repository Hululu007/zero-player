import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../domain/reading_mark.dart';
import 'reading_mark_tools.dart';

final class ReadingMarkSpans {
  final boxes = <ReadingMarkBox>{};
  final marks = ValueNotifier<List<ReadingMark>>(const []);
  final highlights = ValueNotifier<List<ReadingRange>>(const []);

  ReadingRange? selectedRange() {
    int? start, end;
    for (final box in boxes) {
      final selection = box.selected;
      if (selection == null) continue;
      final origin = box.sourceOffset(
        math.min(selection.startOffset, selection.endOffset),
      );
      final limit = box.sourceOffset(
        math.max(selection.startOffset, selection.endOffset),
      );
      if (origin < box.start || limit > box.end || limit <= origin) continue;
      start = start == null ? origin : math.min(start, origin);
      end = end == null ? limit : math.max(end, limit);
    }
    return start == null || end == null ? null : (start: start, end: end);
  }

  bool reveal(int offset, BuildContext within) {
    final boundary = Scrollable.maybeOf(within);
    for (final box in boxes) {
      if (!box.hasSize || offset < box.start || offset >= box.end) continue;
      final glyph = box.glyphBounds(offset);
      final target = box.paragraph;
      if (glyph == null || target == null) continue;
      var scrollable = Scrollable.maybeOf(box.location);
      RenderObject? viewportChild = target;
      while (scrollable != null &&
          scrollable != boundary &&
          viewportChild != null) {
        final viewport = RenderAbstractViewport.maybeOf(viewportChild);
        if (viewport == null) break;
        final position = scrollable.position;
        final reveal = viewport.getOffsetToReveal(
          target,
          .5,
          rect: glyph,
          axis: position.axis,
        );
        position.jumpTo(
          reveal.offset.clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          ),
        );
        viewportChild = (viewport as RenderObject).parent;
        scrollable = Scrollable.maybeOf(scrollable.context);
      }
      return true;
    }
    return false;
  }

  void dispose() {
    marks.dispose();
    highlights.dispose();
  }
}

class ReadingMarkSpan extends StatefulWidget {
  const ReadingMarkSpan(
    this.spans,
    this.start,
    this.end,
    this.child, {
    super.key,
    this.vertical = false,
    this.offsets,
  });

  final ReadingMarkSpans spans;
  final int start, end;
  final Widget child;
  final bool vertical;
  final List<int>? offsets;

  @override
  State<ReadingMarkSpan> createState() => _ReadingMarkSpanState();
}

class _ReadingMarkSpanState extends State<ReadingMarkSpan> {
  final _selection = SelectionListenerNotifier();

  @override
  Widget build(BuildContext context) => SelectionListener(
    selectionNotifier: _selection,
    child: _MarkBox(
      widget.spans,
      widget.start,
      widget.end,
      _selection,
      widget.vertical,
      widget.offsets,
      context,
      child: widget.child,
    ),
  );

  @override
  void dispose() {
    _selection.dispose();
    super.dispose();
  }
}

final class _MarkBox extends SingleChildRenderObjectWidget {
  const _MarkBox(
    this.spans,
    this.start,
    this.end,
    this.selection,
    this.vertical,
    this.offsets,
    this.location, {
    super.child,
  });
  final ReadingMarkSpans spans;
  final int start, end;
  final SelectionListenerNotifier selection;
  final bool vertical;
  final List<int>? offsets;
  final BuildContext location;

  @override
  ReadingMarkBox createRenderObject(BuildContext context) =>
      ReadingMarkBox(spans, start, end, selection, vertical, offsets, location);

  @override
  void updateRenderObject(BuildContext context, ReadingMarkBox renderObject) {
    assert(renderObject.spans == spans);
    renderObject
      ..start = start
      ..end = end
      ..vertical = vertical
      ..offsets = offsets
      ..markNeedsPaint();
  }
}

final class ReadingMarkBox extends RenderProxyBox {
  ReadingMarkBox(
    this.spans,
    this.start,
    this.end,
    this.selection,
    this.vertical,
    this.offsets,
    this.location,
  );
  final ReadingMarkSpans spans;
  final SelectionListenerNotifier selection;
  int start, end;
  bool vertical;
  List<int>? offsets;
  final BuildContext location;

  int sourceOffset(int rendered) {
    final mapping = offsets;
    if (mapping == null) return (start + rendered).clamp(start, end);
    return mapping[rendered.clamp(0, mapping.length - 1)];
  }

  int renderedOffset(int source) {
    final mapping = offsets;
    if (mapping == null) return (source - start).clamp(0, end - start);
    var low = 0, high = mapping.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (mapping[mid] < source) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low.clamp(0, mapping.length - 1);
  }

  RenderParagraph? get paragraph {
    RenderParagraph? result;
    void find(RenderObject node) {
      if (result != null) return;
      if (node is RenderParagraph) {
        result = node;
      } else {
        node.visitChildren(find);
      }
    }

    if (child case final child?) find(child);
    return result;
  }

  Rect? glyphBounds(int source) {
    final paragraph = this.paragraph;
    if (paragraph == null) return null;
    final text = paragraph.text.toPlainText(includeSemanticsLabels: false);
    final offset = renderedOffset(source);
    if (offset >= text.length) return null;
    final code = text.codeUnitAt(offset);
    final length = code >= 0xD800 && code <= 0xDBFF && offset + 1 < text.length
        ? 2
        : 1;
    return paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: offset, extentOffset: offset + length),
        )
        .firstOrNull
        ?.toRect();
  }

  SelectedContentRange? get selected =>
      selection.registered &&
          selection.selection.status == SelectionStatus.uncollapsed
      ? selection.selection.range
      : null;

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    spans.boxes.add(this);
    spans.marks.addListener(markNeedsPaint);
    spans.highlights.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    spans.marks.removeListener(markNeedsPaint);
    spans.highlights.removeListener(markNeedsPaint);
    spans.boxes.remove(this);
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final marks = spans.marks.value;
    final highlights = spans.highlights.value;
    final paragraph = marks.isEmpty && highlights.isEmpty
        ? null
        : this.paragraph;
    if (paragraph == null) {
      super.paint(context, offset);
      return;
    }
    final origin =
        offset + paragraph.localToGlobal(Offset.zero, ancestor: this);
    void draw(bool behind) {
      for (final mark in marks) {
        if ((mark.style == ReadingMarkStyle.highlight) != behind) continue;
        final from = math.max(start, mark.range.start);
        final to = math.min(end, mark.range.end);
        if (to <= from) continue;
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(
            baseOffset: renderedOffset(from),
            extentOffset: renderedOffset(to),
          ),
        );
        for (final box in boxes) {
          paintReadingMark(
            context.canvas,
            box.toRect().shift(origin),
            mark,
            vertical: vertical,
          );
        }
      }
    }

    draw(true);
    for (final highlight in highlights) {
      if (highlight.start >= end || highlight.end <= start) continue;
      final paint = Paint()
        ..color = const Color(0xFFE88C00).withValues(alpha: .48);
      for (final bounds in paragraph.getBoxesForSelection(
        TextSelection(
          baseOffset: renderedOffset(highlight.start),
          extentOffset: renderedOffset(highlight.end),
        ),
      )) {
        context.canvas.drawRect(bounds.toRect().shift(origin), paint);
      }
    }
    super.paint(context, offset);
    draw(false);
  }
}

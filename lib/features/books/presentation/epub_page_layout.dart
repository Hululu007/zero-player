import 'dart:math' as math;

import 'package:flutter/rendering.dart';

import 'reading_mark_span.dart';

typedef EpubPageSlice = ({double start, double end, int? sourceOffset});
typedef _PageBounds = ({double start, double end});
typedef _EpubLine = ({
  _PageBounds bounds,
  ReadingMarkBox box,
  RenderParagraph? paragraph,
  String text,
  Offset? caret,
});

/// Measures the HTML on its render thread without monopolizing a frame.
final class EpubPageLayout {
  EpubPageLayout({
    required Iterable<ReadingMarkBox> boxes,
    required double Function(ReadingMarkBox) topOf,
    required double extent,
    required double viewport,
  }) {
    _steps = _paginate(
      boxes.toList(growable: false),
      topOf,
      extent,
      viewport,
    ).iterator;
  }

  final pages = <EpubPageSlice>[];
  late final Iterator<void> _steps;

  bool completeFrame() {
    final budget = Stopwatch()..start();
    do {
      if (!_steps.moveNext()) return true;
    } while (budget.elapsedMicroseconds < 7000);
    return false;
  }

  Iterable<void> _paginate(
    List<ReadingMarkBox> boxes,
    double Function(ReadingMarkBox) topOf,
    double extent,
    double viewport,
  ) sync* {
    final rows = <_EpubLine>[];
    for (final box in boxes) {
      if (!box.attached || !box.hasSize || box.size.isEmpty) continue;
      final top = topOf(box);
      final paragraph = box.paragraph;
      if (paragraph != null) {
        final lineTop =
            top + paragraph.localToGlobal(Offset.zero, ancestor: box).dy;
        final text = paragraph.text.toPlainText();
        for (final line in paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: text.length),
        )) {
          if (line.bottom > line.top) {
            final inset = math.min(.25, (line.right - line.left) / 2);
            rows.add((
              bounds: (start: lineTop + line.top, end: lineTop + line.bottom),
              box: box,
              paragraph: paragraph,
              text: text,
              caret: Offset(
                line.direction == TextDirection.ltr
                    ? line.left + inset
                    : line.right - inset,
                (line.top + line.bottom) / 2,
              ),
            ));
          }
        }
      } else {
        rows.add((
          bounds: (start: top, end: top + box.size.height),
          box: box,
          paragraph: null,
          text: '',
          caret: null,
        ));
      }
      yield null;
    }
    rows.sort((a, b) {
      final top = a.bounds.start.compareTo(b.bounds.start);
      return top != 0 ? top : a.box.start.compareTo(b.box.start);
    });

    final occupied = <_PageBounds>[];
    for (final line in rows) {
      final row = line.bounds;
      if (occupied.isEmpty || row.start >= occupied.last.end) {
        occupied.add(row);
      } else if (row.end > occupied.last.end) {
        occupied.last = (start: occupied.last.start, end: row.end);
      }
      yield null;
    }

    var start = 0.0;
    var index = 0, firstLine = 0;
    while (true) {
      final limit = math.min(extent, start + viewport);
      final firstOccupied = index;
      while (index < occupied.length && occupied[index].end <= limit) {
        index++;
      }
      var end = limit;
      if (limit < extent && index < occupied.length) {
        final next = occupied[index];
        if (index > firstOccupied &&
            next.start > start + 1 &&
            next.start < limit) {
          end = next.start;
        }
      }
      while (firstLine < rows.length &&
          rows[firstLine].bounds.start < start - .01) {
        firstLine++;
      }
      final anchor =
          firstLine < rows.length && rows[firstLine].bounds.start < end
          ? _lineAnchor(rows[firstLine])
          : null;
      pages.add((start: start, end: end, sourceOffset: anchor));
      if (end >= extent) return;
      start = end;
      yield null;
    }
  }
}

final _visibleCharacter = RegExp(r'\S');

int _lineAnchor(_EpubLine line) {
  final paragraph = line.paragraph;
  final caret = line.caret;
  if (paragraph == null || !paragraph.attached || caret == null) {
    return line.box.start;
  }
  final start = paragraph.getPositionForOffset(caret).offset;
  // A line break and its following indentation can share one source offset.
  // Anchor to the first visible character so reopening resolves the same line.
  final visible = _visibleCharacter.allMatches(line.text, start).firstOrNull;
  final offset = line.box.sourceOffset(visible?.start ?? start);
  return offset.clamp(
    line.box.start,
    math.max(line.box.start, line.box.end - 1),
  );
}

int epubPageForPixels(List<EpubPageSlice> pages, double pixels) {
  var low = 0;
  var high = pages.length;
  while (low + 1 < high) {
    final mid = (low + high) ~/ 2;
    if (pages[mid].start <= pixels + .01) {
      low = mid;
    } else {
      high = mid;
    }
  }
  return low;
}

final class EpubPageClip extends CustomClipper<Rect> {
  const EpubPageClip(this.height);

  final double height;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width, height.clamp(0.0, size.height));

  @override
  bool shouldReclip(covariant EpubPageClip oldClipper) =>
      height != oldClipper.height;
}

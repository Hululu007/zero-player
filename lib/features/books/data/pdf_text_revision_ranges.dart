part of 'pdf_text_revision.dart';

const _unalignedPdfRange = FormatException('PDF 选区无法与原始文字对象精确对齐');
const _pdfObjectSpacing = FormatException('请保留原文字对象之间的空格并调整改写长度');

typedef _PdfTextRun = ({
  _Handle object,
  bool generated,
  int start,
  int end,
  int firstGlyph,
  int lastGlyph,
});
typedef _PdfEditPart = ({_PdfTextRun run, int start, int end, bool spaceAfter});

List<_PdfTextChange> _combinePdfObjectPatches(
  String raw,
  List<_PdfObjectPatch> patches,
) {
  final objects = <_Handle, List<_PdfObjectPatch>>{};
  for (final patch in patches) {
    objects.putIfAbsent(patch.run.object, () => []).add(patch);
  }
  return [for (final item in objects.entries) _patchPdfObject(raw, item.value)];
}

_PdfTextChange _patchPdfObject(String raw, List<_PdfObjectPatch> patches) {
  patches.sort((a, b) => b.start.compareTo(a.start));
  final run = patches.first.run;
  var text = raw.substring(run.start, run.end);
  var bounds = patches.first.bounds;
  var remaining = run.end;
  for (final patch in patches) {
    if (patch.run != run || patch.end > remaining) throw _unalignedPdfRange;
    text = text.replaceRange(
      patch.start - run.start,
      patch.end - run.start,
      patch.replacement,
    );
    remaining = patch.start;
    final next = patch.bounds;
    bounds = _checkedPdfBox(
      math.max(bounds.left, next.left),
      math.max(bounds.bottom, next.bottom),
      math.min(bounds.right, next.right),
      math.min(bounds.top, next.top),
    );
  }
  return (object: run.object, text: text, bounds: bounds);
}

// The reader formats CRLF and runs of spaces. Only map the selection when the
// whole visible page still aligns in order, including repeated phrases.
PdfTextEdit _alignPdfRange(String raw, PdfTextEdit edit) {
  if (raw == edit.displayed) return edit;
  var rawIndex = 0;
  var start = -1;
  var end = -1;
  for (var index = 0; index <= edit.displayed.length; index++) {
    if (index == edit.start) start = rawIndex;
    if (index == edit.end) end = rawIndex;
    if (index == edit.displayed.length) break;
    if (rawIndex >= raw.length) throw _unalignedPdfRange;
    if (raw.codeUnitAt(rawIndex) == 0x0d &&
        rawIndex + 1 < raw.length &&
        raw.codeUnitAt(rawIndex + 1) == 0x0a) {
      rawIndex++;
    }
    final unit = raw.codeUnitAt(rawIndex++);
    if (edit.displayed.codeUnitAt(index) != unit) throw _unalignedPdfRange;
    if (unit == 0x20) {
      while (rawIndex < raw.length && raw.codeUnitAt(rawIndex) == 0x20) {
        rawIndex++;
      }
    }
  }
  // The formatter can omit spaces after the last visible character.
  // Keep the selection end before those spaces when it ends at that character.
  while (rawIndex < raw.length && raw.codeUnitAt(rawIndex) == 0x20) {
    rawIndex++;
  }
  if (rawIndex != raw.length || start < 0 || end <= start) {
    throw _unalignedPdfRange;
  }
  return (
    section: edit.section,
    displayed: raw,
    start: start,
    end: end,
    quote: raw.substring(start, end),
    replacement: edit.replacement,
  );
}

List<List<_PdfEditPart>> _pdfEditLines(
  List<_PdfTextRun> runs,
  PdfTextEdit edit,
) {
  final selection = runs
      .where((run) => run.start < edit.end && run.end > edit.start)
      .toList();
  if (selection.isEmpty ||
      selection.first.object == ffi.nullptr ||
      selection.last.object == ffi.nullptr) {
    throw _unalignedPdfRange;
  }
  final seen = <_Handle>{};
  final repeated = <_Handle>{};
  for (final run in runs) {
    if (!seen.add(run.object)) repeated.add(run.object);
  }
  final lines = [<_PdfEditPart>[]];
  for (final (index, run) in selection.indexed) {
    if (run.object == ffi.nullptr) {
      if (!run.generated || run.start < edit.start || run.end > edit.end) {
        throw _unalignedPdfRange;
      }
      final separator = edit.displayed.substring(run.start, run.end);
      if (separator == '\r\n' || separator == '\n') {
        if (lines.last.isEmpty) throw _unalignedPdfRange;
        lines.add([]);
      } else if (separator != ' ') {
        throw _unalignedPdfRange;
      }
      continue;
    }
    if (repeated.contains(run.object)) throw _unalignedPdfRange;
    final next = index + 1 < selection.length ? selection[index + 1] : null;
    lines.last.add((
      run: run,
      start: math.max(run.start, edit.start),
      end: math.min(run.end, edit.end),
      spaceAfter:
          next != null &&
          next.generated &&
          next.end - next.start == 1 &&
          edit.displayed.codeUnitAt(next.start) == 0x20,
    ));
  }
  return lines;
}

List<String> _splitPdfReplacement(
  String replacement,
  List<_PdfEditPart> parts,
) {
  if (parts.length == 1) return [replacement];
  var offset = 0;
  // Keep at least one character in each affected object and retain any gap
  // represented by a space inserted by the PDF text extractor.
  var remaining = parts.length + parts.where((part) => part.spaceAfter).length;
  final pieces = <String>[];
  for (final (index, part) in parts.indexed) {
    final space = part.spaceAfter ? 1 : 0;
    remaining -= 1 + space;
    final limit = replacement.length - remaining - space;
    if (limit <= offset) throw _pdfObjectSpacing;
    var end = limit;
    if (index < parts.length - 1) {
      end = math.min(limit, offset + part.end - part.start);
      if (part.spaceAfter) {
        end = _closestPdfSpace(replacement, offset, limit, end);
      } else if (!versionTextBoundary(replacement, end)) {
        end += end - 1 == offset ? 1 : -1;
      }
    }
    if (end <= offset || end > limit) throw _pdfObjectSpacing;
    final piece = replacement.substring(offset, end);
    if (piece.trim().isEmpty) throw _pdfObjectSpacing;
    pieces.add(piece);
    offset = end + space;
  }
  return pieces;
}

int _closestPdfSpace(String text, int offset, int limit, int desired) {
  var left = desired;
  var right = desired + 1;
  while (left > offset || right <= limit) {
    if (left > offset && text.codeUnitAt(left) == 0x20) return left;
    if (right <= limit && text.codeUnitAt(right) == 0x20) return right;
    left--;
    right++;
  }
  throw _pdfObjectSpacing;
}

_PdfBox _checkedPdfBox(double left, double bottom, double right, double top) {
  if (!left.isFinite ||
      !bottom.isFinite ||
      !right.isFinite ||
      !top.isFinite ||
      left > right ||
      bottom > top) {
    throw _unalignedPdfRange;
  }
  return (left: left, bottom: bottom, right: right, top: top);
}

_PdfBox _unionPdfBoxes(_PdfBox a, _PdfBox b) => (
  left: math.min(a.left, b.left),
  bottom: math.min(a.bottom, b.bottom),
  right: math.max(a.right, b.right),
  top: math.max(a.top, b.top),
);

bool _containsInk(_PdfBox original, _PdfBox revised) {
  const margin = 0.5;
  return revised.left >= original.left - margin &&
      revised.bottom >= original.bottom - margin &&
      revised.right <= original.right + margin &&
      revised.top <= original.top + margin;
}

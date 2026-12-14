import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';

import '../domain/book_text_version.dart';
import '../domain/rich_document_access.dart';
import '../domain/rich_work_history.dart';
import 'local_book.dart';
import 'local_pdf_document.dart';
import 'pdf_text_permissions.dart';

part 'pdf_edition_writing.dart';
part 'pdf_text_revision_ranges.dart';

typedef PdfTextEdit = RichTextEdit;
String? _replacePdfTextOnWorker(
  ({int address, List<PdfTextEdit> edits, String library, bool preview}) input,
) {
  try {
    _PdfiumTextEditor(ffi.DynamicLibrary.open(input.library)).replace(
      ffi.Pointer.fromAddress(input.address),
      input.edits,
      preview: input.preview,
    );
    return null;
  } on FormatException catch (error) {
    return error.message;
  } on ArgumentError {
    return '当前 PDFium 不支持文字写出';
  }
}

String _fixedPdfiumPath() {
  final file = Pdfrx.pdfiumModulePath;
  if (file != null) return file;
  if (Platform.isAndroid) return 'libpdfium.so';
  if (Platform.isWindows) {
    final folder = File(Platform.resolvedExecutable).parent.path;
    return p.join(folder, 'pdfium.dll');
  }
  throw const FormatException('此平台暂无 PDF 文字写出能力');
}

typedef _Handle = ffi.Pointer<ffi.Void>;
typedef _NativeCount = ffi.Int Function(_Handle);
typedef _DartCount = int Function(_Handle);
typedef _NativeItem = _Handle Function(_Handle, ffi.Int);
typedef _DartItem = _Handle Function(_Handle, int);
typedef _NativeHandle = _Handle Function(_Handle);
typedef _NativeClose = ffi.Void Function(_Handle);
typedef _PdfBox = ({double left, double bottom, double right, double top});
typedef _PdfLineLayout = ({
  double baseline,
  double left,
  double right,
  List<_PdfBox> bounds,
});
typedef _PdfTextChange = ({_Handle object, String text, _PdfBox bounds});
typedef _PdfObjectPatch = ({
  _PdfTextRun run,
  int start,
  int end,
  String replacement,
  _PdfBox bounds,
});
typedef _NativeBounds =
    ffi.Int Function(
      _Handle,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
    );
typedef _DartBounds =
    int Function(
      _Handle,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
      ffi.Pointer<ffi.Float>,
    );

final class _PdfiumTextEditor {
  _PdfiumTextEditor(this.library);
  final ffi.DynamicLibrary library;

  late final _loadPage = library.lookupFunction<_NativeItem, _DartItem>(
    'FPDF_LoadPage',
  );
  late final _closePage = library
      .lookupFunction<_NativeClose, void Function(_Handle)>('FPDF_ClosePage');
  late final _loadText = library.lookupFunction<_NativeHandle, _NativeHandle>(
    'FPDFText_LoadPage',
  );
  late final _closeText = library
      .lookupFunction<_NativeClose, void Function(_Handle)>(
        'FPDFText_ClosePage',
      );
  late final _charCount = library.lookupFunction<_NativeCount, _DartCount>(
    'FPDFText_CountChars',
  );
  late final _char = library
      .lookupFunction<
        ffi.UnsignedInt Function(_Handle, ffi.Int),
        int Function(_Handle, int)
      >('FPDFText_GetUnicode');
  late final _textObject = library.lookupFunction<_NativeItem, _DartItem>(
    'FPDFText_GetTextObject',
  );
  late final _isGenerated = library
      .lookupFunction<
        ffi.Int Function(_Handle, ffi.Int),
        int Function(_Handle, int)
      >('FPDFText_IsGenerated');
  late final _origin = library
      .lookupFunction<
        ffi.Int Function(
          _Handle,
          ffi.Int,
          ffi.Pointer<ffi.Double>,
          ffi.Pointer<ffi.Double>,
        ),
        int Function(
          _Handle,
          int,
          ffi.Pointer<ffi.Double>,
          ffi.Pointer<ffi.Double>,
        )
      >('FPDFText_GetCharOrigin');
  late final _looseBox = library
      .lookupFunction<
        ffi.Int Function(_Handle, ffi.Int, ffi.Pointer<_PdfiumRect>),
        int Function(_Handle, int, ffi.Pointer<_PdfiumRect>)
      >('FPDFText_GetLooseCharBox');
  late final _objectCount = library.lookupFunction<_NativeCount, _DartCount>(
    'FPDFPage_CountObjects',
  );
  late final _object = library.lookupFunction<_NativeItem, _DartItem>(
    'FPDFPage_GetObject',
  );
  late final _signatureCount = library.lookupFunction<_NativeCount, _DartCount>(
    'FPDF_GetSignatureCount',
  );
  late final _generate = library.lookupFunction<_NativeCount, _DartCount>(
    'FPDFPage_GenerateContent',
  );
  late final _bounds = library.lookupFunction<_NativeBounds, _DartBounds>(
    'FPDFPageObj_GetBounds',
  );
  late final _setText = library
      .lookupFunction<
        ffi.Int Function(_Handle, ffi.Pointer<Utf16>),
        int Function(_Handle, ffi.Pointer<Utf16>)
      >('FPDFText_SetText');

  static const _overflow = FormatException('改写超出原文字布局，请缩短内容');
  static const _horizontalRows = FormatException('请选择 PDF 中连续且从上到下排列的横排文字');
  static const _columnOrder = FormatException('PDF 选区的栏序或间距无法精确对齐');
  static const _verticalText = FormatException('请选择同一方向、从上到下排列的 PDF 竖排文字');
  static const _verticalOrder = FormatException('PDF 的竖排列重叠或列序无法对齐');
  static const _baselineTolerance = 0.5;

  void replace(
    _Handle document,
    List<PdfTextEdit> edits, {
    required bool preview,
  }) {
    if (_signatureCount(document) != 0) {
      throw const FormatException('带数字签名的 PDF 无法直接写出修改版');
    }
    if (preview) {
      // Historical alternatives can reference the same span. Load each page
      // anew, and leave its content stream untouched when testing its bounds.
      for (final edit in edits) {
        _replacePage(document, [edit], generate: false);
      }
    } else {
      _replacePage(document, edits, generate: true);
    }
  }

  void _replacePage(
    _Handle document,
    List<PdfTextEdit> edits, {
    required bool generate,
  }) {
    final first = edits.first;
    final page = _loadPage(document, first.section);
    if (page == ffi.nullptr) throw _unalignedPdfRange;
    try {
      final text = _loadText(page);
      if (text == ffi.nullptr) throw _unalignedPdfRange;
      final List<_PdfTextChange> changes;
      try {
        final runs = _readRuns(text, first.displayed);
        final patches = <_PdfObjectPatch>[];
        for (final edit in edits) {
          if (edit.section != first.section ||
              edit.displayed != first.displayed) {
            throw _unalignedPdfRange;
          }
          final lines = _pdfEditLines(runs, edit);
          _checkPageObjects(page, lines.expand((parts) => parts));
          patches.addAll(_plan(text, edit, lines));
        }
        changes = _combinePdfObjectPatches(first.displayed, patches);
      } finally {
        _closeText(text);
      }
      using((arena) {
        for (final change in changes) {
          final input = change.text.toNativeUtf16(allocator: arena);
          if (_setText(change.object, input) == 0) throw _unalignedPdfRange;
          if (!_containsInk(
            change.bounds,
            _coordinates(change.object, arena),
          )) {
            throw _overflow;
          }
        }
      });
      if (!generate) {
        _checkWrittenText(page, changes);
        return;
      }
      if (_generate(page) == 0) {
        throw const FormatException('PDF 页面无法安全重新生成');
      }
    } finally {
      _closePage(page);
    }
  }

  // PDFium can report success when the embedded font drops a glyph.
  void _checkWrittenText(_Handle page, List<_PdfTextChange> changes) {
    final text = _loadText(page);
    if (text == ffi.nullptr) throw _pdfFontEncoding;
    try {
      final actual = {
        for (final change in changes) change.object: StringBuffer(),
      };
      final count = _charCount(text);
      for (var index = 0; index < count; index++) {
        if (_isGenerated(text, index) != 0) continue;
        final buffer = actual[_textObject(text, index)];
        buffer?.writeCharCode(_char(text, index));
      }
      for (final change in changes) {
        if (actual[change.object]!.toString() != change.text) {
          throw _pdfFontEncoding;
        }
      }
    } finally {
      _closeText(text);
    }
  }

  void _checkPageObjects(_Handle page, Iterable<_PdfEditPart> parts) {
    final missing = {for (final part in parts) part.run.object};
    final count = _objectCount(page);
    for (var index = 0; index < count && missing.isNotEmpty; index++) {
      missing.remove(_object(page, index));
    }
    if (missing.isNotEmpty) throw _unalignedPdfRange;
  }

  List<_PdfTextRun> _readRuns(_Handle text, String raw) {
    final glyphs = _charCount(text);
    if (glyphs < 1 || glyphs > raw.length) throw _unalignedPdfRange;
    final visible = StringBuffer();
    final runs = <_PdfTextRun>[];
    for (var index = 0; index < glyphs; index++) {
      final start = visible.length;
      visible.writeCharCode(_char(text, index));
      final kind = _isGenerated(text, index);
      if (kind < 0) throw _unalignedPdfRange;
      final generated = kind == 1;
      final object = generated ? ffi.nullptr : _textObject(text, index);
      final previous = runs.lastOrNull;
      if (previous != null &&
          previous.object == object &&
          previous.generated == generated) {
        runs[runs.length - 1] = (
          object: object,
          generated: generated,
          start: previous.start,
          end: visible.length,
          firstGlyph: previous.firstGlyph,
          lastGlyph: index,
        );
      } else {
        runs.add((
          object: object,
          generated: generated,
          start: start,
          end: visible.length,
          firstGlyph: index,
          lastGlyph: index,
        ));
      }
    }
    if (visible.toString() != raw) throw _unalignedPdfRange;
    return runs;
  }

  List<_PdfObjectPatch> _plan(
    _Handle text,
    PdfTextEdit edit,
    List<List<_PdfEditPart>> lines,
  ) => using((arena) {
    final drafts = edit.replacement.split('\n');
    if (drafts.length != lines.length ||
        drafts.any((line) => line.trim().isEmpty)) {
      throw const FormatException('请为 PDF 的每个选中原行保留一行草稿');
    }
    final slots = lines.length == 1 && lines.single.length == 1
        ? [
            [_coordinates(lines.single.single.run.object, arena)],
          ]
        : _orderedLineBounds(text, lines, arena);
    final changes = <_PdfObjectPatch>[];
    for (final (line, parts) in lines.indexed) {
      final pieces = _splitPdfReplacement(drafts[line], parts);
      for (final (index, part) in parts.indexed) {
        changes.add((
          run: part.run,
          start: part.start,
          end: part.end,
          replacement: pieces[index],
          bounds: slots[line][index],
        ));
      }
    }
    return changes;
  });

  List<List<_PdfBox>> _orderedLineBounds(
    _Handle text,
    List<List<_PdfEditPart>> lines,
    Arena arena,
  ) {
    final vertical = _isVerticalSelection(text, lines, arena);
    final layout = [
      for (final parts in lines)
        _lineBounds(text, parts, arena, vertical: vertical),
    ];
    if (vertical) {
      _checkVerticalOrder(layout);
    } else {
      _checkHorizontalOrder(layout);
    }
    return [for (final line in layout) line.bounds];
  }

  bool _isVerticalSelection(
    _Handle text,
    List<List<_PdfEditPart>> lines,
    Arena arena,
  ) {
    final origin = arena<ffi.Double>(2);
    for (final parts in lines) {
      final first = parts.first.run.firstGlyph;
      final last = parts.last.run.lastGlyph;
      if (first == last) continue;
      final (x1, y1) = _glyphOrigin(text, first, origin);
      final (x2, y2) = _glyphOrigin(text, last, origin);
      if ((x2 - x1).abs() > _baselineTolerance) return false;
      if ((y2 - y1).abs() > _baselineTolerance) return y2 < y1;
    }
    return false;
  }

  void _checkHorizontalOrder(List<_PdfLineLayout> layout) {
    double? previousBaseline;
    bool? movesRight;
    var columnBoundary = 0.0;
    var columnLeft = double.infinity;
    var columnRight = double.negativeInfinity;
    for (final (:baseline, :left, :right, bounds: _) in layout) {
      if (previousBaseline != null &&
          baseline >= previousBaseline - _baselineTolerance) {
        // A new column restarts the vertical order, but its rows must stay
        // outside the horizontal span of every column already traversed.
        if (movesRight != false && left > columnRight + _baselineTolerance) {
          movesRight = true;
          columnBoundary = columnRight;
        } else if (movesRight != true &&
            right < columnLeft - _baselineTolerance) {
          movesRight = false;
          columnBoundary = columnLeft;
        } else {
          throw _columnOrder;
        }
        columnLeft = left;
        columnRight = right;
      } else {
        if (movesRight == true && left <= columnBoundary + _baselineTolerance ||
            movesRight == false &&
                right >= columnBoundary - _baselineTolerance) {
          throw _columnOrder;
        }
        columnLeft = math.min(columnLeft, left);
        columnRight = math.max(columnRight, right);
      }
      previousBaseline = baseline;
    }
  }

  void _checkVerticalOrder(List<_PdfLineLayout> layout) {
    var previous = layout.first;
    bool? movesRight;
    for (final column in layout.skip(1)) {
      final rightward = column.left > previous.right + _baselineTolerance;
      final leftward = column.right < previous.left - _baselineTolerance;
      if ((!rightward && !leftward) ||
          (movesRight != null && movesRight != rightward)) {
        throw _verticalOrder;
      }
      movesRight = rightward;
      previous = column;
    }
  }

  _PdfLineLayout _lineBounds(
    _Handle text,
    List<_PdfEditPart> parts,
    Arena arena, {
    required bool vertical,
  }) {
    final origin = arena<ffi.Double>(2);
    final box = arena<_PdfiumRect>();
    double? baseline;
    var previousAdvance = double.negativeInfinity;
    var left = double.infinity;
    var right = double.negativeInfinity;
    final bounds = <_PdfBox>[];
    for (final part in parts) {
      var slot = _coordinates(part.run.object, arena);
      for (
        var glyph = part.run.firstGlyph;
        glyph <= part.run.lastGlyph;
        glyph++
      ) {
        final (x, y) = _glyphOrigin(text, glyph, origin);
        if (_looseBox(text, glyph, box) == 0) throw _unalignedPdfRange;
        final advance = vertical ? -y : x;
        final cross = vertical ? x : y;
        baseline ??= cross;
        if (advance < previousAdvance ||
            (cross - baseline).abs() > _baselineTolerance) {
          throw vertical ? _verticalText : _horizontalRows;
        }
        previousAdvance = advance;
        final cell = box.ref;
        slot = _unionPdfBoxes(
          slot,
          _checkedPdfBox(cell.left, cell.bottom, cell.right, cell.top),
        );
      }
      bounds.add(slot);
      left = math.min(left, slot.left);
      right = math.max(right, slot.right);
    }
    return (baseline: baseline!, left: left, right: right, bounds: bounds);
  }

  (double, double) _glyphOrigin(
    _Handle text,
    int glyph,
    ffi.Pointer<ffi.Double> point,
  ) {
    if (_origin(text, glyph, point, point + 1) == 0 ||
        !point[0].isFinite ||
        !point[1].isFinite) {
      throw _unalignedPdfRange;
    }
    return (point[0], point[1]);
  }

  _PdfBox _coordinates(_Handle object, Arena arena) {
    final box = arena<ffi.Float>(4);
    if (_bounds(object, box, box + 1, box + 2, box + 3) == 0) {
      throw _unalignedPdfRange;
    }
    return _checkedPdfBox(box[0], box[1], box[2], box[3]);
  }
}

final class _PdfiumRect extends ffi.Struct {
  @ffi.Float()
  external double left;
  @ffi.Float()
  external double top;
  @ffi.Float()
  external double right;
  @ffi.Float()
  external double bottom;
}

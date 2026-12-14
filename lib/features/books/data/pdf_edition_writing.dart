part of 'pdf_text_revision.dart';

const _pdfFontEncoding = FormatException('页面字体无法准确写出这段文字');

typedef PdfEditionResult = ({
  Uint8List bytes,
  List<String> changed,
  List<String>? pageTexts,
});
typedef _PdfPageStamp = ({
  double width,
  double height,
  int rotation,
  String digest,
});
typedef _PdfEditRequest = ({int section, PdfTextEdit Function(String) resolve});
typedef _PdfPageEdits = ({
  int section,
  String original,
  List<PdfTextEdit> displayed,
  List<PdfTextEdit> native,
});

/// Rewrites selectable text in a copy of a PDF and reopens the result.
Future<Uint8List> writePdfTextRevision(
  Uint8List original,
  PdfTextEdit selection,
  void Function() check,
) async {
  final result = await _writePdfEdition(original, [
    (section: selection.section, resolve: (_) => selection),
  ], check);
  return result.bytes;
}

Future<PdfEditionResult> buildPdfEdition(
  Uint8List original,
  List<RichWorkPatch> patches,
  void Function() check, {
  bool includeText = false,
}) => _writePdfEdition(
  original,
  [
    for (final patch in patches)
      (section: patch.section, resolve: patch.resolve),
  ],
  check,
  includeText: includeText,
);

/// Validates every historical alternative on the original page, without
/// generating changed page content or publishing a document.
Future<int> verifyPdfEditionPatches(
  Uint8List original,
  List<RichWorkPatch> patches,
  void Function() check,
) => _withWritablePdf(original, check, (document) async {
  final address = await document.useNativeDocumentHandle((value) => value);
  await for (final page in _pdfEditionPages(document, [
    for (final patch in patches)
      (section: patch.section, resolve: patch.resolve),
  ], check)) {
    await _runPdfTextEditor(address, page.native, check, preview: true);
  }
  return document.pages.length;
});

Future<PdfEditionResult> _writePdfEdition(
  Uint8List original,
  List<_PdfEditRequest> requests,
  void Function() check, {
  bool includeText = false,
}) => _withWritablePdf(original, check, (document) async {
  if (requests.isEmpty) throw const FormatException('此版本没有已采用的改写');
  final outline = await document.loadOutline();
  final before = <_PdfPageStamp>[];
  for (final page in document.pages) {
    check();
    before.add(await _stampPdfPage(page));
  }
  check();
  final address = await document.useNativeDocumentHandle((value) => value);
  final expected = <int, String>{};
  await for (final page in _pdfEditionPages(document, requests, check)) {
    expected[page.section] = _expectedPdfText(page);
    await _runPdfTextEditor(address, page.native, check, preview: false);
  }
  check();
  final result = await document.encodePdf();
  check();
  if (result.length > maxLocalBookBytes) {
    throw const FormatException('PDF 修改版超过大小限制');
  }
  final texts = await _reopenPdfEdition(
    result,
    before,
    outline,
    expected,
    check,
    includeText: includeText,
  );
  check();
  return (bytes: result, changed: expected.values.toList(), pageTexts: texts);
});

Future<T> _withWritablePdf<T>(
  Uint8List bytes,
  void Function() check,
  Future<T> Function(PdfDocument) use,
) async {
  check();
  final PdfDocument document;
  try {
    document = await openLocalPdfBytes(bytes);
  } on PdfException {
    throw const FormatException('PDF 无法打开以校验改写');
  }
  try {
    check();
    if (document.isEncrypted || !pdfAllowsTextCopy(document.permissions)) {
      throw const FormatException('此 PDF 的权限不支持写出修改版');
    }
    return await use(document);
  } finally {
    await document.dispose();
  }
}

Stream<_PdfPageEdits> _pdfEditionPages(
  PdfDocument document,
  Iterable<_PdfEditRequest> requests,
  void Function() check,
) async* {
  final grouped = <int, List<PdfTextEdit Function(String)>>{};
  for (final request in requests) {
    if (request.section < 0 || request.section >= document.pages.length) {
      throw const FormatException('改写引用的 PDF 页面不存在');
    }
    grouped.putIfAbsent(request.section, () => []).add(request.resolve);
  }
  for (final entry in grouped.entries) {
    check();
    final page = document.pages[entry.key];
    final visible = (await page.loadStructuredText()).fullText;
    check();
    final raw = (await page.loadText())?.fullText;
    check();
    if (raw == null) throw _unalignedPdfRange;
    final displayed = [
      for (final resolve in entry.value)
        _checkedPdfEdit(resolve(visible), visible),
    ];
    yield (
      section: entry.key,
      original: visible,
      displayed: displayed,
      native: [for (final edit in displayed) _alignPdfRange(raw, edit)],
    );
  }
}

PdfTextEdit _checkedPdfEdit(PdfTextEdit selection, String visible) {
  final replacement = selection.replacement.replaceAll('\r\n', '\n');
  final (:section, :displayed, :quote, :start, :end, replacement: _) =
      selection;
  if (visible != displayed) throw _unalignedPdfRange;
  if (start < 0 ||
      end <= start ||
      end > displayed.length ||
      !versionTextBoundary(displayed, start) ||
      !versionTextBoundary(displayed, end) ||
      displayed.substring(start, end) != quote ||
      replacement.trim().isEmpty ||
      replacement.length > 12000 ||
      replacement.contains(RegExp(r'[\x00-\x09\x0b-\x1f\x7f]'))) {
    throw const FormatException('PDF 修改版的文本或选区无效');
  }
  return (
    section: section,
    displayed: displayed,
    quote: quote,
    start: start,
    end: end,
    replacement: replacement,
  );
}

String _expectedPdfText(_PdfPageEdits page) {
  final changes = page.displayed.toList()
    ..sort((a, b) => b.start.compareTo(a.start));
  var text = page.original;
  var remaining = text.length;
  for (final edit in changes) {
    if (edit.section != page.section || edit.end > remaining) {
      throw const FormatException('同一 PDF 页中的改写选区重叠');
    }
    text = text.replaceRange(edit.start, edit.end, edit.replacement);
    remaining = edit.start;
  }
  return text;
}

Future<void> _runPdfTextEditor(
  int address,
  List<PdfTextEdit> edits,
  void Function() check, {
  required bool preview,
}) async {
  check();
  final problem = await PdfrxEntryFunctions.instance.compute(
    _replacePdfTextOnWorker,
    (
      address: address,
      edits: edits,
      library: _fixedPdfiumPath(),
      preview: preview,
    ),
  );
  check();
  if (problem != null) throw FormatException(problem);
}

Future<_PdfPageStamp> _stampPdfPage(PdfPage page) async => (
  width: page.width,
  height: page.height,
  rotation: page.rotation.index,
  digest: versionTextDigest((await page.loadText())?.fullText ?? ''),
);

Future<List<String>?> _reopenPdfEdition(
  Uint8List result,
  List<_PdfPageStamp> before,
  List<PdfOutlineNode> outline,
  Map<int, String> expected,
  void Function() check, {
  required bool includeText,
}) async {
  const invalid = FormatException('PDF 修改版重新打开后的页面或目录校验失败');
  final reopened = await openLocalPdfBytes(result);
  try {
    check();
    if (reopened.pages.length != before.length) throw invalid;
    final table = await reopened.loadOutline();
    if (table.length != outline.length ||
        table.indexed.any((item) => item.$2 != outline[item.$1])) {
      throw invalid;
    }
    final texts = includeText ? <String>[] : null;
    var units = 0;
    for (final (index, page) in reopened.pages.indexed) {
      check();
      final previous = before[index];
      if (page.width != previous.width ||
          page.height != previous.height ||
          page.rotation.index != previous.rotation) {
        throw invalid;
      }
      if (!expected.containsKey(index) &&
          await _stampPdfPage(page) != previous) {
        throw invalid;
      }
      if (includeText || expected.containsKey(index)) {
        final text = (await page.loadStructuredText()).fullText;
        if (expected[index] case final desired? when desired != text) {
          throw _pdfFontEncoding;
        }
        if (texts != null) {
          units += text.length;
          if (units * 2 > maxLocalBookBytes) {
            throw const FormatException('PDF 的全文文本超过写出大小限制');
          }
          texts.add(text);
        }
      }
    }
    check();
    return texts;
  } finally {
    await reopened.dispose();
  }
}

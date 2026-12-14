part of 'rich_book.dart';

Future<Uint8List> writeEpubTextRevision({
  required Uint8List bytes,
  required int section,
  required String displayed,
  required String quote,
  required int start,
  required int end,
  required String replacement,
  required String Function(String) canonicalText,
  // Check the exact reopened text in the caller's policy context.
  void Function(String)? validateRevisedText,
}) async {
  final edit = (
    section: section,
    displayed: displayed,
    quote: quote,
    start: start,
    end: end,
    replacement: replacement,
  );
  final revised = await Isolate.run(
    () => _writeEpubRevisions(_loadEpubRevision(bytes), [edit], canonicalText),
  );
  validateRevisedText?.call(revised.changed.single);
  return revised.bytes;
}

typedef EpubEditionResult = ({
  Uint8List bytes,
  List<RichSection> sections,
  List<String> changed,
});

Future<EpubEditionResult> buildEpubEdition(
  Uint8List bytes,
  List<RichWorkPatch> patches,
) => Isolate.run(() {
  final source = _loadEpubRevision(bytes);
  return _writeEpubRevisions(
    source,
    _resolveEditionPatches(source, patches),
    EpubSource.canonicalText,
  );
});

Future<int> verifyEpubEditionPatches(
  Uint8List bytes,
  List<RichWorkPatch> patches,
) => Isolate.run(() {
  final source = _loadEpubRevision(bytes);
  final payloads = <int, List<int>>{};
  final files = {
    for (final entry in source.files.fileHeaders)
      p.posix.normalize(entry.filename): entry.file!,
  };
  for (final edit in _resolveEditionPatches(source, patches)) {
    final original = payloads.putIfAbsent(
      edit.section,
      () => _verifiedEpubEntry(files[source.paths[edit.section]]!),
    );
    _editEpubNode(original, edit);
  }
  return source.book.sections.length;
});

typedef _EpubRevisionSource = ({
  RichBook book,
  List<String> paths,
  ZipDirectory files,
});

_EpubRevisionSource _loadEpubRevision(Uint8List bytes) {
  final paths = <String>[];
  final original = _readEpub(
    bytes,
    internalLinks: true,
    recordSpine: paths.addAll,
  );
  final files = ZipDirectory()..read(InputMemoryStream(bytes));
  final mimeEntry = files.fileHeaders
      .where((header) => header.filename == 'mimetype')
      .firstOrNull
      ?.file;
  if (mimeEntry == null ||
      utf8.decode(_verifiedEpubEntry(mimeEntry)) != 'application/epub+zip') {
    throw const FormatException('EPUB 文件类型记录无效');
  }
  if (files.fileHeaders.any(
    (entry) => const {
      'META-INF/signatures.xml',
      'META-INF/rights.xml',
    }.contains(p.posix.normalize(entry.filename)),
  )) {
    throw const FormatException('带签名或权利记录的 EPUB 无法直接写出修改版');
  }
  return (book: original, paths: paths, files: files);
}

List<RichTextEdit> _resolveEditionPatches(
  _EpubRevisionSource source,
  List<RichWorkPatch> patches,
) {
  final canonical = <int, String>{};
  final edits = <RichTextEdit>[];
  for (final patch in patches) {
    _requireEditableSection(source, patch.section);
    final body = canonical.putIfAbsent(
      patch.section,
      () => EpubSource.canonicalText(source.book.sections[patch.section].html),
    );
    final edit = patch.resolve(body);
    _checkEpubTextEdit(edit);
    edits.add(edit);
  }
  return edits;
}

void _requireEditableSection(_EpubRevisionSource source, int section) {
  final paths = source.paths;
  if (section < 0 ||
      section >= paths.length ||
      paths.where((path) => path == paths[section]).length != 1) {
    throw const FormatException('选区与 EPUB 原件的独立章节不匹配');
  }
}

void _checkEpubTextEdit(RichTextEdit edit) {
  final (:displayed, :quote, :start, :end, :replacement, section: _) = edit;
  if (replacement.trim().isEmpty ||
      replacement.length > 12000 ||
      replacement.runes.any(
        (value) =>
            (value < 0x20 && value != 0x9 && value != 0xA && value != 0xD) ||
            (value >= 0xD800 && value <= 0xDFFF) ||
            value == 0xFFFE ||
            value == 0xFFFF,
      ) ||
      start < 0 ||
      end <= start ||
      end > displayed.length ||
      !versionTextBoundary(displayed, start) ||
      !versionTextBoundary(displayed, end) ||
      displayed.substring(start, end) != quote) {
    throw const FormatException('EPUB 修改版的选区无效');
  }
}

EpubEditionResult _writeEpubRevisions(
  _EpubRevisionSource source,
  List<RichTextEdit> edits,
  String Function(String) canonicalText,
) {
  final targets = <String, List<RichTextEdit>>{};
  final canonical = <int, String>{};
  if (edits.isEmpty) throw const FormatException('此版本没有已采用的改写');
  for (final edit in edits) {
    _checkEpubTextEdit(edit);
    _requireEditableSection(source, edit.section);
    final body = canonical.putIfAbsent(
      edit.section,
      () => canonicalText(source.book.sections[edit.section].html),
    );
    if (body != edit.displayed) {
      throw const FormatException('选区与 EPUB 原件的独立章节不匹配');
    }
    targets.putIfAbsent(source.paths[edit.section], () => []).add(edit);
  }
  final output = Archive();
  const mime = 'application/epub+zip';
  output.addFile(
    ArchiveFile.noCompress('mimetype', mime.length, ascii.encode(mime)),
  );
  final expected = <int, String>{};
  for (final header in source.files.fileHeaders) {
    final file = header.file!;
    final path = p.posix.normalize(file.filename);
    if (path == 'mimetype') continue;
    if (file.filename.endsWith('/')) {
      output.addFile(ArchiveFile.directory(file.filename));
      continue;
    }
    var payload = _verifiedEpubEntry(file);
    if (targets[path] case final changes?) {
      final changed = _applyEpubEdits(payload, changes);
      payload = changed.bytes;
      expected[changes.first.section] = changed.text;
    }
    output.addFile(ArchiveFile(file.filename, payload.length, payload));
  }
  final revised = Uint8List.fromList(ZipEncoder().encode(output));
  if (revised.length > maxLocalBookBytes) {
    throw const FormatException('EPUB 修改版超过大小限制');
  }
  final reopened = _readEpub(revised, internalLinks: true);
  _requireReopenedEpub(source.book, reopened, expected, canonicalText);
  return (
    bytes: revised,
    sections: reopened.sections,
    changed: expected.values.toList(),
  );
}

({List<int> bytes, String text}) _applyEpubEdits(
  List<int> payload,
  List<RichTextEdit> edits,
) {
  edits.sort((a, b) => b.start.compareTo(a.start));
  var text = edits.first.displayed;
  var start = text.length;
  for (final edit in edits) {
    if (edit.end > start ||
        text.substring(edit.start, edit.end) != edit.quote) {
      throw const FormatException('EPUB 章节内的改写选区重叠');
    }
    final changed = _editEpubNode(payload, (
      section: edit.section,
      displayed: text,
      quote: edit.quote,
      start: edit.start,
      end: edit.end,
      replacement: edit.replacement,
    ));
    payload = changed.bytes;
    text = changed.text;
    start = edit.start;
  }
  return (bytes: payload, text: text);
}

void _requireReopenedEpub(
  RichBook original,
  RichBook reopened,
  Map<int, String> expected,
  String Function(String) canonicalText,
) {
  const failure = FormatException('修改版 EPUB 的目录或正文核验失败');
  if (reopened.sections.length != original.sections.length) throw failure;
  for (final (index, section) in reopened.sections.indexed) {
    final first = original.sections[index];
    final text = expected[index];
    if (text == null
        ? first != section
        : first.title != section.title || canonicalText(section.html) != text) {
      throw failure;
    }
  }
}

final _epubSpace = RegExp(r'\s+');
final _epubHtmlDoctype = RegExp(r'<!DOCTYPE[ \t\r\n]+html[ \t\r\n]*>');
const _epubTextBlocks = {
  'article',
  'aside',
  'blockquote',
  'dd',
  'div',
  'dt',
  'figure',
  'figcaption',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'li',
  'p',
  'pre',
  'section',
  'td',
  'th',
};
const _epubParagraphContainers = {'article', 'body', 'div', 'main', 'section'};

typedef _EpubTextSpan = ({XmlText text, XmlElement block, int from, int to});
typedef _EpubTextPatch = ({List<_EpubTextSpan> spans, String replacement});

({List<int> bytes, String text}) _editEpubNode(
  List<int> bytes,
  RichTextEdit edit,
) {
  final (:start, :end, :displayed, :quote, :replacement, section: _) = edit;
  final xml = utf8.decode(bytes);
  final declarations = _xmlDeclarations.allMatches(xml).take(2).toList();
  if (declarations.isNotEmpty &&
      (declarations.length != 1 ||
          _epubHtmlDoctype.matchAsPrefix(xml, declarations.single.start) ==
              null)) {
    throw const FormatException('这个 EPUB 章节无法安全写出');
  }
  final document = XmlDocument.parse(xml);
  final body = document.descendantElements
      .where((element) => element.name.local == 'body')
      .singleOrNull;
  if (body == null) throw const FormatException('EPUB 章节缺少正文');
  final indexed = StringBuffer();
  final selected = <_EpubTextSpan>[];
  void visit(XmlNode node, XmlElement block) {
    if (node is XmlText) {
      final from = indexed.length;
      indexed.write(node.value.replaceAll(_epubSpace, ' '));
      if (start < indexed.length && end > from && from < indexed.length) {
        selected.add((
          text: node,
          block: block,
          from: from,
          to: indexed.length,
        ));
      }
      return;
    }
    if (node is! XmlElement) return;
    if (node.name.local == 'svg' &&
        node.namespaceUri == 'http://www.w3.org/2000/svg') {
      // The reader represents the complete illustration as one image.
      indexed.write('\uFFFC');
      return;
    }
    if (const {'img', 'br'}.contains(node.name.local)) indexed.write('\uFFFC');
    final owner = _epubTextBlocks.contains(node.name.local) ? node : block;
    for (final child in node.children) {
      visit(child, owner);
    }
  }

  visit(body, body);
  if (selected.isEmpty ||
      indexed.toString() != displayed ||
      selected.first.from > start ||
      selected.last.to < end ||
      quote.contains('\uFFFC')) {
    throw const FormatException('请选择 EPUB 中可以定位的连续文字');
  }
  final changes = _planEpubTextPatches(selected, replacement);
  final expected = StringBuffer();
  var cursor = 0;
  for (final patch in changes) {
    final from = patch.spans.first.from.clamp(start, end);
    final to = patch.spans.last.to.clamp(start, end);
    expected.write(displayed.substring(cursor, from));
    expected.write(patch.replacement.replaceAll(_epubSpace, ' '));
    _applyEpubTextPatch(patch, from, to);
    cursor = to;
  }
  expected.write(displayed.substring(cursor));
  return (
    bytes: utf8.encode(document.toXmlString()),
    text: expected.toString(),
  );
}

List<_EpubTextPatch> _planEpubTextPatches(
  List<_EpubTextSpan> selected,
  String replacement,
) {
  if (selected.every((span) => span.block == selected.first.block)) {
    return [(spans: selected, replacement: replacement)];
  }
  const discontinuous = FormatException('请选择 EPUB 中同一段落或相邻的正文段落');
  final paragraphs = <List<_EpubTextSpan>>[];
  for (final span in selected) {
    if (span.block.name.local != 'p') {
      if (_epubLayoutPadding(span.text)) continue;
      throw discontinuous;
    }
    if (paragraphs.isNotEmpty) {
      final previous = paragraphs.last.first.block;
      if (span.block == previous) {
        paragraphs.last.add(span);
        continue;
      }
      if (_nextEpubParagraph(previous) != span.block) throw discontinuous;
    }
    paragraphs.add([span]);
  }
  if (paragraphs.length < 2) throw discontinuous;
  final lines = replacement.split(RegExp(r'\r\n?|\n'));
  if (lines.length != paragraphs.length ||
      lines.any((line) => line.trim().isEmpty)) {
    throw const FormatException('跨段改写时，请为每个选中的原段落输入一行草稿');
  }
  return [
    for (final (index, paragraph) in paragraphs.indexed)
      (spans: paragraph, replacement: lines[index]),
  ];
}

bool _epubLayoutPadding(XmlNode node) =>
    node is XmlComment || node is XmlText && node.value.trim().isEmpty;

bool _isEpubParagraphContainer(XmlElement element) =>
    _epubParagraphContainers.contains(element.name.local) &&
    (element.namespaceUri == null ||
        element.namespaceUri == 'http://www.w3.org/1999/xhtml');

// Only wrappers used for document flow can bridge two selected paragraphs.
// A semantic block (even an empty one) still interrupts their adjacency.
XmlNode? _nextEpubParagraph(XmlElement paragraph) {
  var next = _afterEpubFlowNode(paragraph);
  while (next != null) {
    if (next is XmlElement && _isEpubParagraphContainer(next)) {
      next = next.children.firstOrNull ?? _afterEpubFlowNode(next);
    } else if (_epubLayoutPadding(next)) {
      next = _afterEpubFlowNode(next);
    } else {
      return next;
    }
  }
  return null;
}

XmlNode? _afterEpubFlowNode(XmlNode node) {
  var current = node;
  while (true) {
    if (current.nextSibling case final sibling?) return sibling;
    final parent = current.parent;
    if (parent is! XmlElement || !_isEpubParagraphContainer(parent)) {
      return null;
    }
    current = parent;
  }
}

void _applyEpubTextPatch(_EpubTextPatch patch, int start, int end) {
  for (final (index, span) in patch.spans.indexed) {
    final raw = span.text.value;
    final width = span.to - span.from;
    final from = _epubRawOffset(raw, (start - span.from).clamp(0, width));
    final to = _epubRawOffset(raw, (end - span.from).clamp(0, width));
    span.text.replace(
      XmlText(raw.replaceRange(from, to, index == 0 ? patch.replacement : '')),
    );
  }
}

int _epubRawOffset(String raw, int target) {
  var index = 0;
  var compressed = 0;
  for (final whitespace in _epubSpace.allMatches(raw)) {
    final plain = whitespace.start - index;
    if (target <= compressed + plain) return index + target - compressed;
    compressed += plain + 1;
    index = whitespace.end;
  }
  return index + target - compressed;
}

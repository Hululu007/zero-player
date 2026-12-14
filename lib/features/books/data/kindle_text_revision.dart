import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:kindle_unpack/kindle_unpack.dart' as kindle;

import '../domain/book_text_version.dart';
import '../domain/rich_document_access.dart';
import '../domain/rich_work_history.dart';
import 'epub_source.dart';
import 'kindle_book.dart';
import 'kindle_kf8_positions.dart';
import 'kindle_kf8_revision.dart';
import 'kindle_text.dart';
import 'rich_book.dart';

const _unsupported = FormatException('此 Kindle 原件的编码、布局或定位索引暂不支持写出修改版');
final _spaces = RegExp(r'\s+');
final _pageBreak = RegExp(r'<(?:mbp:)?pagebreak\b[^>]*>', caseSensitive: false);
final _byteLinks = RegExp(r'\bfilepos\b|kindle:pos:', caseSensitive: false);

typedef KindleEditionResult = ({
  Uint8List bytes,
  List<RichSection> sections,
  List<String> changed,
});

typedef _KindleRevisionSource = ({
  kindle.PdbFile file,
  kindle.KindleSection section,
  String? markup,
  Uint8List primary,
  Uint8List styles,
  Kf8RevisionFlows? flows,
  Kf8RevisionLayout? layout,
  KindleNavigationIndexes? navigation,
});
typedef _KindleRevisionInput = ({
  kindle.PdbFile container,
  _KindleRevisionSource primary,
  _KindleRevisionSource? legacy,
});
typedef _KindleSectionEdition = ({
  Uint8List bytes,
  Map<int, Uint8List> indexes,
  KindleBytePositions positions,
  Map<int, String> expected,
});
typedef _KindleNodeRange = ({dom.Text node, int start, int end});
typedef _KindleTextChange = ({int start, int end, String replacement});
typedef _KindleMarkupPart = ({String markup, int offset, int? kf8Part});

Future<Uint8List> writeKindleTextRevision({
  required Uint8List bytes,
  required RichTextEdit edit,
  required String Function(String) canonicalText,
}) => Isolate.run(() {
  _checkKindleEdit(edit);
  final before = readKindleBook(bytes);
  if (edit.section < 0 ||
      edit.section >= before.sections.length ||
      canonicalText(before.sections[edit.section].html) != edit.displayed) {
    throw const FormatException('选区与 Kindle 原件的章节不匹配');
  }
  return _buildKindleVersion(bytes, before, [edit], canonicalText).bytes;
});

Future<KindleEditionResult> buildKindleEdition(
  Uint8List bytes,
  List<RichWorkPatch> patches,
) => Isolate.run(() {
  final original = readKindleBook(bytes);
  return _buildKindleVersion(
    bytes,
    original,
    _resolveKindlePatches(original, patches),
    EpubSource.canonicalText,
  );
});

Future<int> verifyKindleEditionPatches(
  Uint8List bytes,
  List<RichWorkPatch> patches,
) => Isolate.run(() {
  final book = readKindleBook(bytes);
  final edits = _resolveKindlePatches(book, patches);
  final source = _loadKindleRevision(bytes);
  _verifySectionPatches(source.primary, edits);
  if (source.legacy case final legacy?) {
    _verifySectionPatches(legacy, _legacyEdits(source.primary, legacy, edits));
  }
  return book.sections.length;
});

void _verifySectionPatches(
  _KindleRevisionSource source,
  List<RichTextEdit> edits,
) {
  final chapters = _kindleChapters(source, edits.map((edit) => edit.section));
  final originalLength = source.section.palmDoc.textLength;
  final unchanged = _rewriteKindleSection(source, const {});
  _kindleAuxiliaryRecords(source, source.primary.length, unchanged.indexes);
  final encoding = source.section.mobi.textEncoding;
  for (final edit in edits) {
    final chapter = chapters[edit.section]!;
    final planned = chapter.plan([edit]).single;
    final old = chapter.part.markup.substring(
      planned.start - chapter.part.offset,
      planned.end - chapter.part.offset,
    );
    final revisedLength =
        originalLength +
        _encodeKindleMarkup(planned.replacement, encoding).length -
        _encodeKindleMarkup(old, encoding).length;
    _requireKindleTextCapacity(source.section.palmDoc, revisedLength);
  }
}

List<RichTextEdit> _resolveKindlePatches(
  RichBook book,
  List<RichWorkPatch> patches,
) {
  final canonical = <int, String>{};
  return [
    for (final patch in patches)
      patch.resolve(
        canonical.putIfAbsent(patch.section, () {
          if (patch.section >= book.sections.length) {
            throw const FormatException('改写引用的 Kindle 章节不存在');
          }
          return EpubSource.canonicalText(book.sections[patch.section].html);
        }),
      ),
  ];
}

void _checkKindleEdit(RichTextEdit edit) {
  final (:displayed, :quote, :start, :end, :replacement, section: _) = edit;
  if (start < 0 ||
      end <= start ||
      end > displayed.length ||
      !versionTextBoundary(displayed, start) ||
      !versionTextBoundary(displayed, end) ||
      displayed.substring(start, end) != quote ||
      replacement.trim().isEmpty ||
      replacement.length > 12000 ||
      replacement.runes.any(
        (rune) =>
            rune < 0x20 && rune != 9 && rune != 10 && rune != 13 ||
            rune >= 0xd800 && rune <= 0xdfff ||
            rune >= 0xfffe && rune <= 0xffff,
      )) {
    throw const FormatException('Kindle 修改版的选区或文字无效');
  }
}

KindleEditionResult _buildKindleVersion(
  Uint8List bytes,
  RichBook before,
  List<RichTextEdit> edits,
  String Function(String) canonicalText,
) {
  if (edits.isEmpty) throw const FormatException('此版本没有已采用的改写');
  final source = _loadKindleRevision(bytes);
  final modern = _planKindleSection(source.primary, edits);
  final legacy = source.legacy;
  final companion = legacy == null
      ? null
      : _planKindleSection(legacy, _legacyEdits(source.primary, legacy, edits));
  final result = _packKindleRevision(bytes, source, modern, companion);
  final after = readKindleBook(result);
  _requireReopenedKindle(
    before,
    after,
    modern.expected,
    canonicalText,
    legacy: source.primary.section.mobi.fileVersion < 8,
  );
  if (companion != null) {
    _requireReopenedKindle(
      readKindleBook(bytes, legacy: true),
      readKindleBook(result, legacy: true),
      companion.expected,
      canonicalText,
      legacy: true,
    );
  }
  return (
    bytes: result,
    sections: after.sections,
    changed: modern.expected.values.toList(),
  );
}

_KindleSectionEdition _planKindleSection(
  _KindleRevisionSource source,
  List<RichTextEdit> edits,
) {
  final targets = <int, List<RichTextEdit>>{};
  for (final edit in edits) {
    targets.putIfAbsent(edit.section, () => []).add(edit);
  }
  return _rewriteKindleSection(source, targets);
}

_KindleSectionEdition _rewriteKindleSection(
  _KindleRevisionSource source,
  Map<int, List<RichTextEdit>> targets,
) {
  final chapters = _kindleChapters(source, targets.keys);
  final expected = <int, String>{};
  final changes = <_KindleTextChange>[];
  final partChanges = <int, List<KindleByteEdit>>{};
  final encoding = source.section.mobi.textEncoding;
  for (final entry in chapters.entries) {
    final chapter = entry.value;
    final edits = targets[entry.key]!;
    final planned = chapter.plan(edits);
    if (chapter.part.kf8Part case final int part) {
      partChanges[part] = _kindleByteEdits(
        chapter.part.markup,
        planned,
        encoding,
      );
    } else {
      changes.addAll(planned);
    }
    expected[entry.key] = _assembleKindleText(chapter.text, [
      for (final edit in edits)
        (
          start: edit.start,
          end: edit.end,
          replacement: edit.replacement.replaceAll(_spaces, ' '),
        ),
    ]);
  }
  final indexed = source.layout?.rewrite(partChanges);
  if (indexed != null) {
    return (
      bytes: indexed.bytes,
      indexes: indexed.indexes,
      positions: indexed.positions,
      expected: expected,
    );
  }
  final byteEdits = _kindleByteEdits(source.markup!, changes, encoding);
  final positions = KindleBytePositions(source.primary.length, byteEdits);
  final combined =
      source.section.mobi.fileVersion == 8
            ? byteEdits
            : [
                ...byteEdits,
                ...relocateMobiFilePositions(source.primary, positions),
              ]
        ..sort((a, b) => a.start.compareTo(b.start));
  return (
    bytes: _applyKindleByteEdits(source.primary, combined),
    indexes: source.navigation!.relocate(positions),
    positions: positions,
    expected: expected,
  );
}

Uint8List _applyKindleByteEdits(Uint8List bytes, List<KindleByteEdit> edits) {
  if (edits.isEmpty) return bytes;
  final result = BytesBuilder(copy: false);
  var offset = 0;
  for (final edit in edits) {
    if (edit.start < offset || edit.end > bytes.length) throw _unsupported;
    result
      ..add(Uint8List.sublistView(bytes, offset, edit.start))
      ..add(edit.replacement);
    offset = edit.end;
  }
  result.add(Uint8List.sublistView(bytes, offset));
  return result.takeBytes();
}

void _requireReopenedKindle(
  RichBook before,
  RichBook after,
  Map<int, String> expected,
  String Function(String) canonicalText, {
  bool legacy = false,
}) {
  const invalid = FormatException('Kindle 修改版的正文或目录核验失败');
  if (after.title != before.title ||
      after.author != before.author ||
      after.sections.length != before.sections.length) {
    throw invalid;
  }
  for (final (index, section) in after.sections.indexed) {
    final original = before.sections[index];
    final text = expected[index];
    if (text == null
        ? section != original &&
              !(legacy && _sameLegacySection(section, original))
        : section.title != original.title ||
              section.vertical != original.vertical ||
              canonicalText(section.html) != text) {
      throw invalid;
    }
  }
}

bool _sameLegacySection(RichSection left, RichSection right) {
  if (left.title != right.title ||
      left.text != right.text ||
      left.vertical != right.vertical) {
    return false;
  }
  // Reading HTML can retain Classic MOBI's numeric filepos attributes.
  return left.html.replaceAll(_legacyLinkOffset, '') ==
      right.html.replaceAll(_legacyLinkOffset, '');
}

final _legacyLinkOffset = RegExp(r'\bfilepos="[0-9]{1,10}"');

_KindleRevisionInput _loadKindleRevision(Uint8List original) {
  try {
    final file = kindle.PdbFile.parse(original);
    final layout = kindle.KindleFile.inspect(file);
    if (file.header.appInfoId != 0 ||
        file.header.sortInfoId != 0 ||
        ByteData.sublistView(original).getUint32(72) != 0) {
      throw _unsupported;
    }
    final modern = layout.kf8;
    final classic = layout.mobi7;
    final selected = modern ?? classic!;
    final boundary = classic?.exth?.kf8BoundaryRecord;
    if (modern == null &&
        boundary != null &&
        boundary != 0 &&
        boundary != kindle.MobiHeader.unset) {
      throw _unsupported;
    }
    final legacy = modern != null && classic != null
        ? _loadKindleSection(
            kindleSectionRecords(file, classic, next: modern),
            classic,
          )
        : null;
    return (
      container: file,
      primary: _loadKindleSection(
        kindleSectionRecords(file, selected),
        selected,
      ),
      legacy: legacy,
    );
  } on kindle.KindleUnpackException {
    throw invalidKindle;
  } on RangeError {
    throw invalidKindle;
  }
}

_KindleRevisionSource _loadKindleSection(
  kindle.PdbFile file,
  kindle.KindleSection section,
) {
  final mobi = section.mobi;
  final palm = section.palmDoc;
  // Retain the actual directory and write plain records without its old cache.
  final navigationTrailer =
      kindleHeaderIndex(file.records.first.data, kindleNcxField) != null;
  if (palm.isEncrypted || mobi.hasDrm) throw const KindleProtected();
  if (mobi.fileVersion < 6 ||
      mobi.fileVersion > 8 ||
      (section.recordOffset > 0 && mobi.fileVersion != 8) ||
      mobi.textEncoding != 65001 && mobi.textEncoding != 1252 ||
      (mobi.extraDataFlags & ~(navigationTrailer ? 3 : 1)) != 0) {
    throw _unsupported;
  }
  final raw = decodeKindleText(file, section);
  final length = palm.textLength;
  if (raw.skip(length).any((byte) => byte != 0)) throw _unsupported;
  final payload = Uint8List.sublistView(raw, 0, length);
  final flows = Kf8RevisionFlows.read(file, section, payload);
  final primaryLength = flows?.primaryLength ?? length;
  final primary = Uint8List.sublistView(payload, 0, primaryLength);
  final styles = Uint8List.sublistView(payload, primaryLength);
  final kf8 = mobi.fileVersion == 8;
  final indexed = kf8 ? Kf8RevisionLayout.read(file, section, primary) : null;
  final markup = indexed == null
      ? _decodableKindleMarkup(primary, mobi.textEncoding, legacy: !kf8)
      : null;
  if (_byteLinks.hasMatch(latin1.decode(styles))) throw _unsupported;
  return (
    file: file,
    section: section,
    markup: markup,
    primary: primary,
    styles: styles,
    flows: flows,
    layout: indexed,
    navigation: indexed == null
        ? KindleNavigationIndexes.read(file, palm.textRecordCount, kf8: kf8)
        : null,
  );
}

String _decodableKindleMarkup(
  Uint8List bytes,
  int encoding, {
  bool indexed = false,
  bool legacy = false,
}) {
  final markup = encoding == 65001
      ? utf8.decode(bytes)
      : decodeKindleWindows1252(bytes);
  if (markup.contains('\u0000') ||
      (!indexed && !legacy && _byteLinks.hasMatch(markup)) ||
      (legacy && hasKf8PositionSyntax(markup)) ||
      _encodeKindleMarkup(markup, encoding).length != bytes.length) {
    throw _unsupported;
  }
  return markup;
}

List<int> _encodeKindleMarkup(String markup, int encoding) => encoding == 65001
    ? utf8.encode(markup)
    : encodeKindleWindows1252Markup(markup);

List<KindleByteEdit> _kindleByteEdits(
  String markup,
  List<_KindleTextChange> changes,
  int encoding,
) {
  changes.sort((a, b) => a.start.compareTo(b.start));
  var character = 0;
  var byte = 0;
  int offset(int next) {
    if (next < character) throw _unsupported;
    byte += _encodeKindleMarkup(
      markup.substring(character, next),
      encoding,
    ).length;
    character = next;
    return byte;
  }

  final edits = <KindleByteEdit>[];
  for (final change in changes) {
    final start = offset(change.start);
    final previous = _encodeKindleMarkup(
      markup.substring(change.start, change.end),
      encoding,
    );
    character = change.end;
    byte += previous.length;
    final replacement = _encodeKindleMarkup(change.replacement, encoding);
    final limit = math.min(previous.length, replacement.length);
    var head = 0;
    while (head < limit && previous[head] == replacement[head]) {
      head++;
    }
    var tail = 0;
    while (tail < limit - head &&
        previous[previous.length - 1 - tail] ==
            replacement[replacement.length - 1 - tail]) {
      tail++;
    }
    if (head != previous.length || head != replacement.length) {
      edits.add((
        start: start + head,
        end: byte - tail,
        replacement: replacement.sublist(head, replacement.length - tail),
      ));
    }
  }
  return edits;
}

Map<int, _KindleChapter> _kindleChapters(
  _KindleRevisionSource source,
  Iterable<int> targets,
) {
  final pending = targets.toSet();
  final chapters = <int, _KindleChapter>{};
  if (pending.isEmpty) return chapters;
  for (final (index, (body, part)) in _kindleChapterBodies(source).indexed) {
    if (pending.remove(index)) {
      chapters[index] = _KindleChapter(body, part);
      if (pending.isEmpty) return chapters;
    }
  }
  throw const FormatException('选区所在章节无法映射到 Kindle 原文');
}

Iterable<(dom.Element, _KindleMarkupPart)> _kindleChapterBodies(
  _KindleRevisionSource source,
) sync* {
  for (final part in _kindleMarkupParts(source)) {
    final body = html.parse(part.markup, generateSpans: true).body!;
    if (body.text.trim().isNotEmpty ||
        body.querySelector('img[src],img[recindex],svg') != null) {
      yield (body, part);
    }
  }
}

const _inconsistentKindleLayouts = FormatException('复合 Kindle 两套版式的选区无法准确对应');

List<RichTextEdit> _legacyEdits(
  _KindleRevisionSource primary,
  _KindleRevisionSource legacy,
  List<RichTextEdit> edits,
) {
  if (edits.isEmpty) return const [];
  final keys = {for (final edit in edits) _withoutSpacing(edit.displayed)};
  final modern = _matchingChapters(primary, keys);
  final classic = _matchingChapters(legacy, keys);
  final counterpart = <int, (int, String)>{};
  for (final key in keys) {
    final first = modern[key];
    final second = classic[key];
    if (first == null || second == null || first.length != second.length) {
      throw _inconsistentKindleLayouts;
    }
    // When the complete chapter text repeats, match by its occurrence order.
    for (final (index, (section, _)) in first.indexed) {
      counterpart[section] = second[index];
    }
  }
  var previous = -1;
  final targets = edits.map((edit) => edit.section).toSet().toList()..sort();
  for (final section in targets) {
    final target = counterpart[section];
    if (target == null || target.$1 <= previous) {
      throw _inconsistentKindleLayouts;
    }
    previous = target.$1;
  }
  return [
    for (final edit in edits)
      _reanchorLegacyEdit(edit, counterpart[edit.section]!),
  ];
}

Map<String, List<(int, String)>> _matchingChapters(
  _KindleRevisionSource source,
  Set<String> keys,
) {
  final matches = <String, List<(int, String)>>{};
  for (final (index, (body, part)) in _kindleChapterBodies(source).indexed) {
    final text = _KindleChapter(body, part).text;
    final key = _withoutSpacing(text);
    if (keys.contains(key)) {
      matches.putIfAbsent(key, () => []).add((index, text));
    }
  }
  return matches;
}

String _withoutSpacing(String text) => text.replaceAll(_spaces, '');

RichTextEdit _reanchorLegacyEdit(RichTextEdit edit, (int, String) target) {
  final (section, text) = target;
  final normalizedStart = _withoutSpacing(
    edit.displayed.substring(0, edit.start),
  ).length;
  final normalizedEnd = normalizedStart + _withoutSpacing(edit.quote).length;
  if (normalizedStart == normalizedEnd) throw _inconsistentKindleLayouts;
  final runs = _spaces.allMatches(text).toList();
  final start = _chapterOffset(
    runs,
    normalizedStart,
    afterSpace: _spaces.matchAsPrefix(edit.quote) == null,
  );
  final end = _chapterOffset(
    runs,
    normalizedEnd,
    afterSpace: RegExp(r'\s$').hasMatch(edit.quote),
  );
  final quote = text.substring(start, end);
  if (quote.replaceAll(_spaces, ' ') != edit.quote.replaceAll(_spaces, ' ')) {
    throw _inconsistentKindleLayouts;
  }
  return (
    section: section,
    displayed: text,
    start: start,
    end: end,
    quote: quote,
    replacement: edit.replacement,
  );
}

int _chapterOffset(
  List<RegExpMatch> runs,
  int offset, {
  required bool afterSpace,
}) {
  var spacing = 0;
  for (final run in runs) {
    final boundary = run.start - spacing;
    if (offset < boundary) break;
    if (offset == boundary) return afterSpace ? run.end : run.start;
    spacing += run.end - run.start;
  }
  return offset + spacing;
}

Iterable<_KindleMarkupPart> _kindleMarkupParts(
  _KindleRevisionSource source,
) sync* {
  if (source.layout case final layout?) {
    final encoding = source.section.mobi.textEncoding;
    for (final (i, part) in layout.parts.indexed) {
      yield (
        markup: _decodableKindleMarkup(
          part.displayedBytes,
          encoding,
          indexed: true,
        ),
        offset: 0,
        kf8Part: i,
      );
    }
    return;
  }
  final markup = source.markup!;
  final breaks = source.section.mobi.fileVersion == 8
      ? const <RegExpMatch>[]
      : _pageBreak.allMatches(markup);
  var start = 0;
  for (final boundary in [...breaks, null]) {
    final end = boundary?.start ?? markup.length;
    yield (markup: markup.substring(start, end), offset: start, kf8Part: null);
    start = boundary?.end ?? end;
  }
}

final class _KindleChapter {
  _KindleChapter(dom.Element body, this.part) {
    final plain = StringBuffer();
    void visit(dom.Node node) {
      if (node is dom.Text) {
        final start = plain.length;
        plain.write(node.text.replaceAll(_spaces, ' '));
        if (plain.length > start) {
          _ranges.add((node: node, start: start, end: plain.length));
        }
      } else if (node is dom.Element) {
        if (node.localName == 'br' || node.localName == 'img') {
          plain.write('\uFFFC');
        }
        for (final child in node.nodes) {
          visit(child);
        }
      }
    }

    visit(body);
    text = plain.toString();
  }

  final _KindleMarkupPart part;
  final _ranges = <_KindleNodeRange>[];
  late final String text;

  List<_KindleTextChange> plan(List<RichTextEdit> edits) {
    final sorted = edits.toList()..sort((a, b) => b.start.compareTo(a.start));
    final nodes = <dom.Text, List<_KindleTextChange>>{};
    var boundary = text.length;
    for (final edit in sorted) {
      _checkKindleEdit(edit);
      if (edit.displayed != text || edit.end > boundary) {
        throw const FormatException('Kindle 原件的改写锚点不一致或选区重叠');
      }
      final region = _locate(edit);
      nodes.putIfAbsent(region.node, () => []).add((
        start: edit.start - region.start,
        end: edit.end - region.start,
        replacement: edit.replacement,
      ));
      boundary = edit.start;
    }
    return [
      for (final entry in nodes.entries) _rawEdit(entry.key, entry.value),
    ];
  }

  _KindleNodeRange _locate(RichTextEdit edit) {
    var low = 0;
    var high = _ranges.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_ranges[mid].end <= edit.start) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low == _ranges.length ||
        edit.start < _ranges[low].start ||
        edit.end > _ranges[low].end) {
      throw const FormatException('请选择 Kindle 原文中同一文本片段内的连续文字');
    }
    return _ranges[low];
  }

  _KindleTextChange _rawEdit(dom.Text node, List<_KindleTextChange> edits) {
    final span = node.sourceSpan;
    if (span == null ||
        span.text.contains('<') ||
        html.parseFragment(span.text).text != node.text) {
      throw const FormatException('选区与 Kindle 原文的文字位置不匹配');
    }
    final raw = node.text;
    final changed = _assembleKindleText(raw, [
      for (final edit in edits)
        (
          start: _sourceOffset(raw, edit.start),
          end: _sourceOffset(raw, edit.end),
          replacement: edit.replacement,
        ),
    ]);
    return (
      start: part.offset + span.start.offset,
      end: part.offset + span.end.offset,
      replacement: const HtmlEscape(HtmlEscapeMode.element).convert(changed),
    );
  }
}

String _assembleKindleText(String markup, List<_KindleTextChange> changes) {
  changes.sort((a, b) => a.start.compareTo(b.start));
  final text = StringBuffer();
  var offset = 0;
  for (final change in changes) {
    if (change.start < offset || change.end > markup.length) {
      throw const FormatException('Kindle 原件的文字位置冲突');
    }
    text
      ..write(markup.substring(offset, change.start))
      ..write(change.replacement);
    offset = change.end;
  }
  text.write(markup.substring(offset));
  return text.toString();
}

Uint8List _packKindleRevision(
  Uint8List original,
  _KindleRevisionInput source,
  _KindleSectionEdition primary,
  _KindleSectionEdition? companion,
) {
  try {
    final container = source.container;
    final boundary = source.primary.section.recordOffset - 1;
    final records = <List<int>>[
      if (companion != null) ...[
        ..._writeSectionRecords(source.legacy!, companion),
        container.records[boundary].data,
      ],
      ..._writeSectionRecords(
        source.primary,
        primary,
        legacy: companion?.positions,
      ),
    ];
    if (records.length != container.records.length) throw _unsupported;
    final prefix = Uint8List.fromList(
      original.sublist(0, container.records.first.offset),
    );
    final offsets = ByteData.sublistView(prefix);
    var offset = prefix.length;
    final output = BytesBuilder(copy: false);
    for (final (index, record) in records.indexed) {
      offsets.setUint32(78 + 8 * index, offset);
      offset += record.length;
    }
    output.add(prefix);
    for (final record in records) {
      output.add(record);
    }
    return output.takeBytes();
  } on kindle.KindleUnpackException {
    throw invalidKindle;
  } on RangeError {
    throw invalidKindle;
  }
}

int _sourceOffset(String source, int normalizedOffset) {
  var raw = 0;
  var normalized = 0;
  for (final run in _spaces.allMatches(source)) {
    final unchanged = run.start - raw;
    if (normalizedOffset <= normalized + unchanged) {
      return raw + normalizedOffset - normalized;
    }
    normalized += unchanged + 1;
    raw = run.end;
  }
  return raw + normalizedOffset - normalized;
}

List<List<int>> _writeSectionRecords(
  _KindleRevisionSource source,
  _KindleSectionEdition edition, {
  KindleBytePositions? legacy,
}) {
  final file = source.file;
  final section = source.section;
  final primary = edition.bytes;
  final styles = source.styles;
  final palm = section.palmDoc;
  final width = palm.maxRecordSize;
  final count = palm.textRecordCount;
  final length = primary.length + styles.length;
  _requireKindleTextCapacity(palm, length);
  final edited = styles.isEmpty
      ? primary
      : (BytesBuilder(copy: false)
              ..add(primary)
              ..add(styles))
            .takeBytes();
  final header = Uint8List.fromList(file.records.first.data);
  final fields = ByteData.sublistView(header)
    ..setUint16(0, 1)
    ..setUint32(4, edited.length);
  if (palm.compression == kindle.CompressionType.huffCdic) {
    // The new PalmDOC records contain plain text; drop the dictionary pointers.
    fields
      ..setUint32(0x70, 0)
      ..setUint32(0x74, 0)
      ..setUint32(0x78, 0)
      ..setUint32(0x7c, 0);
  }
  if (section.mobi.extraDataFlags != 0) {
    // The flag offset is measured from the start of record zero.
    fields.setUint16(0xf2, 0);
  }
  relocateKindleReadingStart(
    header,
    section.mobi,
    edition.positions,
    legacy: legacy,
  );
  final records = <List<int>>[header];
  final utf8Text = section.mobi.textEncoding == 65001;
  var from = 0;
  for (var i = 0; i < count; i++) {
    final remaining = count - i - 1;
    var end = math.min(from + width, edited.length - remaining);
    while (utf8Text &&
        end > from &&
        end < edited.length &&
        (edited[end] & 0xc0) == 0x80) {
      end--;
    }
    if (end == from || edited.length - end > width * remaining) {
      throw const FormatException('修改后的文字无法放入原有 Kindle 记录');
    }
    records.add(edited.sublist(from, end));
    from = end;
  }
  records.addAll(
    _kindleAuxiliaryRecords(source, primary.length, edition.indexes),
  );
  return records;
}

void _requireKindleTextCapacity(kindle.PalmDocHeader palm, int length) {
  if (length < palm.textRecordCount ||
      length > maxKindleTextBytes ||
      length > palm.maxRecordSize * palm.textRecordCount) {
    throw const FormatException('修改后的文字超出 Kindle 原有正文记录容量');
  }
}

List<List<int>> _kindleAuxiliaryRecords(
  _KindleRevisionSource source,
  int newPrimaryLength,
  Map<int, Uint8List> revised,
) {
  final file = source.file;
  final section = source.section;
  final oldLength = section.palmDoc.textLength;
  final version = section.mobi.fileVersion;
  final length = newPrimaryLength + source.styles.length;
  final flows = source.flows;
  final dictionary =
      section.palmDoc.compression == kindle.CompressionType.huffCdic
      ? kindleHuffmanRecordRange(file, section)
      : null;
  final indexes = <int, Uint8List>{...revised};
  void assign(int index, Uint8List bytes) {
    if (indexes.containsKey(index)) throw _unsupported;
    indexes[index] = bytes;
  }

  if (flows != null) {
    assign(flows.recordIndex, flows.relocate(newPrimaryLength));
  }
  // Keep unused dictionary slots so other record numbers stay valid.
  if (dictionary != null) {
    for (var index = dictionary.start; index < dictionary.end; index++) {
      assign(index, Uint8List(2));
    }
  }
  return [
    for (
      var index = section.palmDoc.textRecordCount + 1;
      index < file.records.length;
      index++
    )
      indexes[index] ??
          _writeAuxiliary(file.records[index].data, oldLength, length, version),
  ];
}

Uint8List _writeAuxiliary(
  Uint8List record,
  int oldLength,
  int newLength,
  int version,
) {
  if (record.length < 4 && record.every((byte) => byte == 0)) return record;
  if (record.length < 4) throw _unsupported;
  final view = ByteData.sublistView(record);
  final tag = latin1.decode(record.sublist(0, 4));
  switch (tag) {
    case 'FCIS':
      if (record.length < 24 || view.getUint32(20) != oldLength) {
        throw _unsupported;
      }
      return Uint8List.fromList(record)
        ..buffer.asByteData().setUint32(20, newLength);
    case 'FDST':
      final sections = kindle.FdstTable.parse(record);
      if (version != 8 ||
          sections.entries.length != 1 ||
          sections.entries.single.start != 0 ||
          sections.entries.single.end != oldLength) {
        throw _unsupported;
      }
      return Uint8List.fromList(record)
        ..buffer.asByteData().setUint32(16, newLength);
    case 'FLIS':
    case 'GIF8':
    case 'FONT':
      return record;
  }
  final mark = view.getUint32(0);
  if (mark == 0xe98e0d0a || mark == 0x89504e47 || (mark >>> 8) == 0xffd8ff) {
    return record;
  }
  throw _unsupported;
}

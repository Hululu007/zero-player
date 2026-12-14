import 'dart:convert';
import 'dart:typed_data';

import 'package:enough_convert/gbk.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:kindle_unpack/kindle_unpack.dart' as kindle;

import 'kindle_kf8_index.dart';
import 'kindle_kf8_positions.dart';
import 'kindle_kf8_reading_links.dart';
import 'kindle_text.dart';

typedef _Kf8ReadingText = ({
  List<kindle.XhtmlPart> parts,
  List<kindle.SkeletonEntry> skeletons,
  List<kindle.FragmentEntry> fragments,
});

final class KindleProtected implements Exception {
  const KindleProtected();
}

/// Convert reading content in memory so Kindle bytes can use the same EPUB
/// resource handling, text admission, and reader as an ordinary publication.
Uint8List kindleReadingEpub(Uint8List bytes, {bool legacy = false}) {
  try {
    final file = kindle.PdbFile.parse(bytes);
    if (file.header.type != 'BOOK' || file.header.creator != 'MOBI') {
      throw invalidKindle;
    }
    final layout = kindle.KindleFile.inspect(file);
    for (final section in [layout.mobi7, layout.kf8].nonNulls) {
      if (section.palmDoc.isEncrypted || section.mobi.hasDrm) {
        throw const KindleProtected();
      }
    }
    final selected = legacy ? layout.mobi7 : layout.kf8 ?? layout.mobi7;
    if (selected == null) throw invalidKindle;
    final relative = kindleSectionRecords(
      file,
      selected,
      next: selected == layout.mobi7 ? layout.kf8 : null,
    );
    return _readingPackage(file, relative, selected, layout.mobi7);
  } on kindle.KindleUnpackException {
    throw invalidKindle;
  } on RangeError {
    throw invalidKindle;
  }
}

Uint8List _readingPackage(
  kindle.PdbFile original,
  kindle.PdbFile relative,
  kindle.KindleSection section,
  kindle.KindleSection? legacy,
) {
  final raw = decodeKindleText(relative, section);
  if (raw.length >= 4 &&
      ascii.decode(raw.take(4).toList(), allowInvalid: true) == '%MOP') {
    throw const FormatException('暂不支持 Kindle Print Replica 固定版式文件');
  }
  final mobi = section.mobi;
  final encoding = mobi.textEncoding;
  final flows = _readFlows(relative, mobi, raw);
  final images = _images(original, relative, section, legacy);
  final sheets = <int, kindle.EpubAsset>{};
  for (final flow in flows?.flows ?? const <kindle.FlowSection>[]) {
    if (flow.kind == kindle.FlowKind.css) {
      sheets[flow.index] = kindle.EpubAsset(
        name: 'style${flow.index}.css',
        bytes: utf8.encode(_text(flow.bytes, encoding)),
      );
    }
  }
  final kf8 = mobi.fileVersion >= 8
      ? _kindleXhtml(relative, mobi, flows?.primaryHtml?.bytes ?? raw)
      : null;
  final legacyParts = kf8 == null
      ? _legacyReadingParts(relative, section, _text(raw, encoding))
      : null;
  final content =
      legacyParts?.content ??
      kf8!.parts.map((part) => _text(part.bytes, encoding)).toList();
  final imagesByIndex = {for (final image in images) image.blockIndex: image};
  return kindle.EpubBuilder.build(
    metadata: kindle.EpubMetadata(
      identifier: 'urn:kindle:${mobi.uniqueId}',
      title: section.exth?.title ?? mobi.fullName(relative.records.first.data),
      language: section.exth?.language ?? 'und',
      creators: section.exth?.authors ?? const [],
    ),
    parts: _readingParts(
      content,
      imagesByIndex,
      sheets,
      kf8,
      encoding,
      legacyParts?.titles ?? const {},
    ),
    css: sheets.values.toList(),
    images: images,
  );
}

List<kindle.XhtmlPart> _readingParts(
  List<String> content,
  Map<int, kindle.ExtractedImage> images,
  Map<int, kindle.EpubAsset> sheets,
  _Kf8ReadingText? kf8,
  int encoding,
  Map<int, String> legacyTitles,
) {
  if (kf8 == null ||
      kf8.fragments.isEmpty ||
      (encoding != 65001 && encoding != 1252) ||
      !content.any(hasKf8PositionSyntax)) {
    return _packReadingParts(
      content.indexed.map((entry) {
        final (part, text) = entry;
        final document = _fixResources(text, images, sheets);
        final title = legacyTitles[part];
        if (document != null && title != null) {
          final head = document.head!;
          final element =
              head.querySelector('title') ?? dom.Element.tag('title');
          element.text = title;
          if (element.parent == null) head.append(element);
        }
        return document;
      }).nonNulls,
    );
  }
  final documents = <int, dom.Document>{
    for (final (number, text) in content.indexed)
      number: ?_fixResources(text, images, sheets, spans: true),
  };
  resolveKf8ReadingLinks(
    documents,
    kf8.parts,
    kf8.skeletons,
    kf8.fragments,
    encoding,
  );
  return _packReadingParts(documents.values);
}

List<kindle.XhtmlPart> _packReadingParts(Iterable<dom.Document> documents) {
  var total = 0;
  final parts = <kindle.XhtmlPart>[];
  for (final document in documents) {
    final prepared = utf8.encode(document.outerHtml);
    total += prepared.length;
    if (total > 24 << 20) throw invalidKindle;
    parts.add(kindle.XhtmlPart(fileNumber: parts.length, bytes: prepared));
  }
  if (parts.isEmpty) throw invalidKindle;
  return parts;
}

kindle.BookFlows? _readFlows(
  kindle.PdbFile file,
  kindle.MobiHeader mobi,
  Uint8List raw,
) {
  // A single-flow KF8 file can put its content range here instead of an FDST.
  if (mobi.fileVersion < 8 || (mobi.fdstFlowCount ?? 0) <= 1) return null;
  final index = mobi.fdstRecord;
  if (index == null || index == 0 || index == kindle.MobiHeader.unset) {
    return null;
  }
  if (index >= file.records.length || (mobi.fdstFlowCount ?? 0) > 512) {
    throw invalidKindle;
  }
  final fdst = kindle.FdstTable.parse(file.records[index].data);
  if (fdst.entries.length > 512) throw invalidKindle;
  return kindle.BookFlows.split(raw, fdst);
}

_Kf8ReadingText _kindleXhtml(
  kindle.PdbFile file,
  kindle.MobiHeader mobi,
  Uint8List raw,
) {
  final skeletonIndex = mobi.skeletonIndex;
  final fragmentIndex = mobi.fragmentIndex;
  final hasFragments =
      fragmentIndex != null &&
      fragmentIndex != 0 &&
      fragmentIndex != kindle.MobiHeader.unset;
  _Kf8ReadingText singlePart() => (
    parts: [kindle.XhtmlPart(fileNumber: 0, bytes: raw)],
    skeletons: const [],
    fragments: const [],
  );
  if (skeletonIndex == null ||
      skeletonIndex == 0 ||
      skeletonIndex == kindle.MobiHeader.unset) {
    return singlePart();
  }
  kindle.SkeletonTable skeleton;
  try {
    skeleton = kindle.SkeletonTable.parse(file, mobi);
  } on kindle.KindleUnpackException {
    if (!hasFragments) return singlePart();
    rethrow;
  } on RangeError {
    if (!hasFragments) return singlePart();
    rethrow;
  }
  if (!hasFragments && skeleton.entries.length <= 1) return singlePart();
  final fragments = hasFragments
      ? kindle.FragmentTable.parse(file, mobi)
      : const kindle.FragmentTable(entries: []);
  if (skeleton.entries.isEmpty ||
      skeleton.entries.length > 2048 ||
      fragments.entries.length > 16384) {
    throw invalidKindle;
  }
  var lastEnd = 0;
  var fragment = 0;
  for (final part in skeleton.entries) {
    if (part.start < lastEnd ||
        part.end > raw.length ||
        part.fragmentCount > 256 ||
        fragment + part.fragmentCount > fragments.entries.length) {
      throw invalidKindle;
    }
    var end = part.end;
    for (var i = 0; i < part.fragmentCount; i++) {
      end += fragments.entries[fragment++].length;
    }
    if (end > raw.length || end - part.start > 8 << 20) throw invalidKindle;
    lastEnd = end;
  }
  return (
    parts: kindle.XhtmlSplitter.split(
      primaryFlow: raw,
      skeletons: skeleton,
      fragments: fragments,
    ),
    skeletons: skeleton.entries,
    fragments: fragments.entries,
  );
}

List<kindle.ExtractedImage> _images(
  kindle.PdbFile original,
  kindle.PdbFile relative,
  kindle.KindleSection section,
  kindle.KindleSection? legacy,
) {
  final shared =
      legacy != null &&
      section.recordOffset > 0 &&
      legacy.mobi.firstImageIndex < section.recordOffset;
  final records = shared
      ? kindle.PdbFile(
          header: original.header,
          records: original.records.sublist(0, section.recordOffset),
        )
      : relative;
  return kindle.BookImages.extract(
    pdb: records,
    mobi: shared ? legacy.mobi : section.mobi,
  ).all.where((image) => image.data.length <= 8 << 20).take(512).toList();
}

String _text(Uint8List bytes, int encoding) => switch (encoding) {
  65001 => utf8.decode(bytes, allowMalformed: true),
  936 => gbk.decode(bytes),
  _ => decodeKindleWindows1252(bytes),
};

final _legacyBreak = RegExp(
  r'<(?:mbp:)?pagebreak\b[^>]*>',
  caseSensitive: false,
);

({List<String> content, Map<int, String> titles}) _legacyReadingParts(
  kindle.PdbFile file,
  kindle.KindleSection section,
  String markup,
) {
  final breaks = _legacyBreak.allMatches(markup).take(2048).toList();
  if (breaks.length >= 2048) throw invalidKindle;
  final content = <String>[];
  var start = 0;
  for (final split in breaks) {
    content.add(markup.substring(start, split.start));
    start = split.end;
  }
  content.add(markup.substring(start));
  return (
    content: content,
    titles: _legacyTitles(file, section, markup, breaks),
  );
}

Map<int, String> _legacyTitles(
  kindle.PdbFile file,
  kindle.KindleSection section,
  String markup,
  List<RegExpMatch> breaks,
) {
  final encoding = section.mobi.textEncoding;
  final ncx = kindleHeaderIndex(file.records.first.data, kindleNcxField);
  if (ncx == null ||
      (encoding != 65001 && encoding != 1252) ||
      markup.contains('\uFFFD')) {
    return const {};
  }
  // A reading copy can still show its sections if the optional directory is damaged.
  final Kf8RevisionIndex directory;
  try {
    directory = Kf8RevisionIndex.read(
      file,
      ncx,
      section.palmDoc.textRecordCount,
      16384,
    );
  } on FormatException {
    return const {};
  } on kindle.KindleUnpackException {
    return const {};
  } on RangeError {
    return const {};
  }
  final entries =
      [
        for (final (order, row) in directory.entries.indexed)
          if (row.tagMap[1]?.singleOrNull case final int position)
            if (directory.strings[row.tagMap[3]?.singleOrNull]
                case final label?)
              (position: position, order: order, label: _text(label, encoding)),
      ]..sort(
        (left, right) => left.position == right.position
            ? left.order.compareTo(right.order)
            : left.position.compareTo(right.position),
      );
  final titles = <int, String>{};
  var byteEnd = 0;
  var start = 0;
  var next = 0;
  for (final (part, end) in [
    for (final split in breaks) split.end,
    markup.length,
  ].indexed) {
    byteEnd += encoding == 65001
        ? utf8.encode(markup.substring(start, end)).length
        : end - start;
    while (next < entries.length && entries[next].position < byteEnd) {
      final title = entries[next++].label.trim();
      if (title.isNotEmpty) titles.putIfAbsent(part, () => title);
    }
    start = end;
  }
  return titles;
}

dom.Document? _fixResources(
  String markup,
  Map<int, kindle.ExtractedImage> images,
  Map<int, kindle.EpubAsset> sheets, {
  bool spans = false,
}) {
  final document = html.parse(
    markup.replaceAll('\u0000', ''),
    generateSpans: spans && !markup.contains('\u0000'),
  );
  for (final node in document.querySelectorAll('img')) {
    final recindex = int.tryParse(node.attributes['recindex'] ?? '');
    final reference = _kindleReference(node.attributes['src'], 'embed');
    final id = recindex ?? reference;
    if (id case final int number) {
      final image = images[number - 1];
      if (image != null) node.attributes['src'] = '../Images/${image.name}';
    }
  }
  for (final link in document.querySelectorAll('link[rel="stylesheet"]')) {
    final reference = _kindleReference(link.attributes['href'], 'flow');
    if (sheets[reference] case final sheet?) {
      link.attributes['href'] = '../Styles/${sheet.name}';
    }
  }
  final body = document.body!;
  if (body.text.trim().isEmpty && body.querySelector('img[src],svg') == null) {
    return null;
  }
  return document;
}

int? _kindleReference(String? value, String type) {
  final prefix = 'kindle:$type:';
  if (value == null || !value.startsWith(prefix)) return null;
  final id = value.substring(prefix.length).split('?').first;
  return id.length <= 6 ? int.tryParse(id, radix: 32) : null;
}

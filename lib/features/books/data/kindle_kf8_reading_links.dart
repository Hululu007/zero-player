import 'dart:convert';

import 'package:html/dom.dart' as dom;
import 'package:kindle_unpack/kindle_unpack.dart' as kindle;

import 'kindle_kf8_positions.dart';

void resolveKf8ReadingLinks(
  Map<int, dom.Document> documents,
  List<kindle.XhtmlPart> parts,
  List<kindle.SkeletonEntry> skeletons,
  List<kindle.FragmentEntry> fragments,
  int encoding,
) {
  final chapters = <_ReadingChapter>[];
  var spineIndex = 0;
  for (final (i, part) in parts.indexed) {
    final document = documents[i];
    if (document == null) continue;
    final start = skeletons[i].start;
    chapters.add(
      _ReadingChapter(
        document,
        start,
        start + part.bytes.length,
        kindle.XhtmlPart(fileNumber: spineIndex++, bytes: part.bytes).filename,
        encoding,
      ),
    );
  }
  for (final chapter in chapters) {
    for (final link in chapter.document.querySelectorAll('a[href]')) {
      final position = parseKf8Position(link.attributes['href']!);
      if (position == null || position.fragment >= fragments.length) continue;
      final target =
          fragments[position.fragment].insertPosition + position.offset;
      final destination = _findChapter(chapters, target);
      if (destination != null) {
        link.attributes['href'] = Uri(
          path: destination.filename,
          fragment: destination.anchor(target),
        ).toString();
      }
    }
  }
}

_ReadingChapter? _findChapter(List<_ReadingChapter> chapters, int position) {
  var low = 0;
  var high = chapters.length;
  while (low < high) {
    final mid = (low + high) ~/ 2;
    if (chapters[mid].end <= position) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  if (low == chapters.length || chapters[low].start > position) return null;
  return chapters[low];
}

final class _ReadingChapter {
  _ReadingChapter(
    this.document,
    this.start,
    this.end,
    this.filename,
    this._encoding,
  );

  final dom.Document document;
  final int start;
  final int end;
  final String filename;
  final int _encoding;
  late final _anchors = _readAnchors();
  late final _ids = {
    for (final element in document.querySelectorAll('[id]'))
      element.attributes['id']!,
  };

  List<({int position, dom.Element element})> _readAnchors() {
    final elements =
        document.body!
            .querySelectorAll('[id],[name],[aid]')
            .where((element) => element.sourceSpan != null)
            .toList()
          ..sort(
            (a, b) => a.sourceSpan!.start.offset.compareTo(
              b.sourceSpan!.start.offset,
            ),
          );
    var characters = 0;
    var bytes = start;
    final result = <({int position, dom.Element element})>[];
    for (final element in elements) {
      final span = element.sourceSpan!;
      final next = span.start.offset;
      bytes += _encoding == 65001
          ? utf8.encode(span.file.getText(characters, next)).length
          : next - characters;
      result.add((position: bytes, element: element));
      characters = next;
    }
    return result;
  }

  String? anchor(int position) {
    final anchors = _anchors;
    var low = 0;
    var high = anchors.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (anchors[mid].position <= position) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low == 0) return null;
    final element = anchors[low - 1].element;
    final existing = element.attributes['id'];
    if (existing != null && existing.isNotEmpty) return existing;
    var id = 'kf8-anchor-$low';
    while (!_ids.add(id)) {
      id = '$id-';
    }
    element.attributes['id'] = id;
    return id;
  }
}

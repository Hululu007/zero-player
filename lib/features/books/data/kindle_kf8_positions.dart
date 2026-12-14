import 'dart:convert';
import 'dart:typed_data';

import 'package:html/parser.dart' as html;
import 'package:kindle_unpack/kindle_unpack.dart' as kindle;

import 'kindle_kf8_index.dart';

typedef Kf8Position = ({int fragment, int offset});
typedef KindleByteEdit = ({int start, int end, List<int> replacement});

final _positionHref = RegExp(
  r'^kindle:pos:fid:([0-9a-v]{1,10}):off:([0-9a-v]{1,10})$',
  caseSensitive: false,
);
final _positionScheme = RegExp(r'kindle:pos:', caseSensitive: false);
final _legacyPosition = RegExp(r'\bfilepos\b', caseSensitive: false);

bool hasKf8PositionSyntax(String markup) => _positionScheme.hasMatch(markup);

Kf8Position? parseKf8Position(String value) {
  final match = _positionHref.firstMatch(value);
  return match == null
      ? null
      : (
          fragment: int.parse(match[1]!, radix: 32),
          offset: int.parse(match[2]!, radix: 32),
        );
}

int? kindleHeaderIndex(Uint8List record, int offset) {
  if (record.length < 24) return null;
  final header = ByteData.sublistView(record);
  if (offset + 4 > record.length || offset + 4 > 16 + header.getUint32(20)) {
    return null;
  }
  final value = header.getUint32(offset);
  return value == 0 || value == kindle.MobiHeader.unset ? null : value;
}

const kindleNcxField = 0xf4;
const kf8GuideField = 0x104;

void relocateKindleReadingStart(
  Uint8List record,
  kindle.MobiHeader mobi,
  KindleBytePositions positions, {
  KindleBytePositions? legacy,
}) {
  if (!mobi.hasExth) return;
  final fields = ByteData.sublistView(record);
  final begin = 16 + mobi.headerLength;
  if (begin + 12 > record.length || fields.getUint32(begin) != 0x45585448) {
    throw invalidKf8Index;
  }
  final end = begin + fields.getUint32(begin + 4);
  if (end < begin + 12 || end > record.length) throw invalidKf8Index;
  final count = fields.getUint32(begin + 8);
  final starts = <int>[];
  var offset = begin + 12;
  for (var i = 0; i < count; i++) {
    if (offset + 8 > end) throw invalidKf8Index;
    final tag = fields.getUint32(offset);
    final length = fields.getUint32(offset + 4);
    if (length < 8 || offset + length > end) throw invalidKf8Index;
    // EXTH 116: the initial reading position, in bytes of rebuilt text.
    if (tag == 116) {
      if (length != 12) throw invalidKf8Index;
      starts.add(offset + 8);
    }
    offset += length;
  }
  if (legacy != null && starts.length > 2) throw invalidKf8Index;
  for (final (index, at) in starts.indexed) {
    final previous = fields.getUint32(at);
    if (previous == kindle.MobiHeader.unset) continue;
    // A joint KF8 header may carry the MOBI start before its own start.
    final owner = legacy != null && starts.length == 2 && index == 0
        ? legacy
        : positions;
    fields.setUint32(at, owner.offset(previous));
  }
}

final class Kf8PositionLink {
  const Kf8PositionLink(this.position, this._digitsAt, this._width);

  final Kf8Position position;
  final int _digitsAt;
  final int _width;

  KindleByteEdit? relocate(KindleBytePositions positions) {
    final shifted = positions.reference(position).offset;
    if (shifted == position.offset) return null;
    final offset = shifted.toRadixString(32).toUpperCase();
    if (offset.length > _width) throw invalidKf8Index;
    return (
      start: _digitsAt,
      end: _digitsAt + _width,
      replacement: ascii.encode(offset.padLeft(_width, '0')),
    );
  }
}

List<Kf8PositionLink> readKf8PositionLinks(Uint8List bytes) {
  // Latin-1 gives the HTML parser a source span in original byte units.
  final markup = latin1.decode(bytes);
  if (_legacyPosition.hasMatch(markup)) throw invalidKf8Index;
  if (!markup.contains('&') && !_positionScheme.hasMatch(markup)) {
    return const [];
  }
  final document = html.parse(markup, generateSpans: true);
  final links = <Kf8PositionLink>[];
  for (final element in document.querySelectorAll('*')) {
    if (element.localName == 'style' &&
        _positionScheme.hasMatch(element.text)) {
      throw invalidKf8Index;
    }
    for (final attribute in element.attributes.entries) {
      if (!_positionScheme.hasMatch(attribute.value)) continue;
      final span = element.attributeValueSpans?[attribute.key];
      final link = parseKf8Position(attribute.value);
      final value = span?.text;
      if (attribute.key != 'href' || link == null || value != attribute.value) {
        throw invalidKf8Index;
      }
      final width = _positionHref.firstMatch(value!)![2]!.length;
      links.add(Kf8PositionLink(link, span!.end.offset - width, width));
    }
  }
  return links;
}

Iterable<KindleByteEdit> relocateMobiFilePositions(
  Uint8List bytes,
  KindleBytePositions positions,
) sync* {
  final markup = latin1.decode(bytes);
  if (!_legacyPosition.hasMatch(markup)) return;
  final document = html.parse(markup, generateSpans: true);
  for (final element in document.querySelectorAll('[filepos]')) {
    final value = element.attributes['filepos']!;
    final span = element.attributeValueSpans?['filepos'];
    if ((element.localName != 'a' && element.localName != 'reference') ||
        !_decimalPosition.hasMatch(value) ||
        span == null ||
        span.text != value) {
      throw invalidKf8Index;
    }
    final old = int.parse(value);
    final shifted = positions.offset(old);
    if (shifted == old) continue;
    final digits = shifted.toString();
    if (digits.length > value.length) throw invalidKf8Index;
    yield (
      start: span.start.offset,
      end: span.end.offset,
      replacement: ascii.encode(digits.padLeft(value.length, '0')),
    );
  }
}

final _decimalPosition = RegExp(r'^[0-9]{1,10}$');

/// Byte positions in the reconstructed book and positions relative to a KF8
/// fragment both refer to the original text, even when the word count changes.
final class KindleBytePositions {
  KindleBytePositions(
    this._length,
    this._edits, [
    this._originalFragments = const [],
    this._revisedFragments = const [],
  ]) {
    for (final edit in _edits) {
      _deltas.add(
        _deltas.last + edit.replacement.length - (edit.end - edit.start),
      );
    }
  }

  final int _length;
  final List<KindleByteEdit> _edits;
  final List<int> _originalFragments;
  final List<int> _revisedFragments;
  final _deltas = <int>[0];

  int offset(int old) {
    if (old < 0 || old > _length) throw invalidKf8Index;
    var low = 0;
    var high = _edits.length;
    while (low < high) {
      final mid = (low + high) ~/ 2;
      if (_edits[mid].end <= old) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    if (low < _edits.length && old > _edits[low].start) throw invalidKf8Index;
    return old + _deltas[low];
  }

  Kf8Position reference(Kf8Position old) {
    if (old.fragment < 0 ||
        old.fragment >= _originalFragments.length ||
        old.offset < 0) {
      throw invalidKf8Index;
    }
    final target = _originalFragments[old.fragment] + old.offset;
    final shifted = offset(target) - _revisedFragments[old.fragment];
    if (target >= _length || shifted < 0) throw invalidKf8Index;
    return (fragment: old.fragment, offset: shifted);
  }
}

final class KindleNavigationIndexes {
  KindleNavigationIndexes._(this._ncx, this._guide);

  final Kf8RevisionIndex? _ncx;
  final Kf8RevisionIndex? _guide;

  Iterable<Kf8RevisionIndex> get tables => [_ncx, _guide].nonNulls;

  static KindleNavigationIndexes read(
    kindle.PdbFile file,
    int textRecords, {
    bool kf8 = true,
  }) {
    final record = file.records.first.data;
    final ncx = kindleHeaderIndex(record, kindleNcxField);
    final guide = kf8 ? kindleHeaderIndex(record, kf8GuideField) : null;
    return KindleNavigationIndexes._(
      ncx == null ? null : Kf8RevisionIndex.read(file, ncx, textRecords, 16384),
      guide == null
          ? null
          : Kf8RevisionIndex.read(file, guide, textRecords, 2048),
    );
  }

  Map<int, Uint8List> relocate(KindleBytePositions positions) => {
    if (_ncx case final ncx?)
      ...ncx.rewrite([
        for (final row in ncx.entries) _relocateNcx(row, positions),
      ]),
    if (_guide case final guide?)
      ...guide.rewrite([
        for (final row in guide.entries) _relocateGuide(row, positions),
      ]),
  };
}

kindle.IndxEntry _relocateNcx(
  kindle.IndxEntry row,
  KindleBytePositions positions,
) {
  final tags = row.tagMap;
  const known = {1, 2, 3, 4, 5, 6, 21, 22, 23};
  final place = tags[1]?.singleOrNull;
  final span = tags[2]?.singleOrNull;
  final reference = tags[6];
  if (tags.keys.any((tag) => !known.contains(tag)) ||
      (tags[1] != null && place == null) ||
      (tags[2] != null && (span == null || place == null)) ||
      (place == null && reference == null)) {
    throw invalidKf8Index;
  }
  final start = place == null ? null : positions.offset(place);
  return kindle.IndxEntry(
    name: row.name,
    tagMap: {
      ...tags,
      if (start != null) 1: [start],
      if (place != null && start != null && span != null)
        2: [positions.offset(place + span) - start],
      if (reference != null) 6: _relocateReference(reference, positions),
    },
  );
}

kindle.IndxEntry _relocateGuide(
  kindle.IndxEntry row,
  KindleBytePositions positions,
) {
  final tags = row.tagMap;
  final fragment = tags[3]?.singleOrNull;
  final reference = tags[6];
  if (tags.keys.any((tag) => tag != 1 && tag != 3 && tag != 6) ||
      (tags[3] != null && fragment == null) ||
      (reference == null && fragment == null)) {
    throw invalidKf8Index;
  }
  if (fragment != null) positions.reference((fragment: fragment, offset: 0));
  return kindle.IndxEntry(
    name: row.name,
    tagMap: {
      ...tags,
      if (reference != null) 6: _relocateReference(reference, positions),
    },
  );
}

List<int> _relocateReference(
  List<int> reference,
  KindleBytePositions positions,
) {
  if (reference.length != 2) throw invalidKf8Index;
  final relocated = positions.reference((
    fragment: reference[0],
    offset: reference[1],
  ));
  return [relocated.fragment, relocated.offset];
}

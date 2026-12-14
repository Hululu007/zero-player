import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:kindle_unpack/kindle_unpack.dart' as kindle;

import 'kindle_kf8_index.dart';
import 'kindle_kf8_positions.dart';

const _unsupportedFlows = FormatException('此 AZW3 的资源流目录或类型暂不支持写出修改版');

final class Kf8RevisionFlows {
  Kf8RevisionFlows._(this.recordIndex, this._directory, this._entries);

  final int recordIndex;
  final Uint8List _directory;
  final List<kindle.FdstEntry> _entries;

  int get primaryLength => _entries.first.end;

  static Kf8RevisionFlows? read(
    kindle.PdbFile file,
    kindle.KindleSection section,
    Uint8List payload,
  ) {
    final count = section.mobi.fdstFlowCount ?? 0;
    if (section.mobi.fileVersion != 8 || count <= 1) return null;
    final index = section.mobi.fdstRecord;
    if (count > 512 ||
        index == null ||
        index <= section.palmDoc.textRecordCount ||
        index >= file.records.length) {
      throw _unsupportedFlows;
    }
    final record = file.records[index].data;
    if (record.length < 12 ||
        ByteData.sublistView(record).getUint32(8) != count) {
      throw _unsupportedFlows;
    }
    final directory = kindle.FdstTable.parse(record);
    var end = 0;
    for (final entry in directory.entries) {
      if (entry.start != end || entry.end <= end) throw _unsupportedFlows;
      end = entry.end;
    }
    if (end != payload.length) throw _unsupportedFlows;
    final flows = kindle.BookFlows.split(payload, directory).flows;
    if (flows.first.kind != kindle.FlowKind.html ||
        flows.skip(1).any((flow) => flow.kind != kindle.FlowKind.css)) {
      throw _unsupportedFlows;
    }
    return Kf8RevisionFlows._(index, record, directory.entries);
  }

  Uint8List relocate(int newPrimaryLength) {
    final delta = newPrimaryLength - primaryLength;
    if (delta == 0) return _directory;
    final updated = Uint8List.fromList(_directory);
    final fields = ByteData.sublistView(updated);
    for (final (index, entry) in _entries.indexed) {
      final offset = 12 + index * 8;
      if (index > 0) fields.setUint32(offset, entry.start + delta);
      fields.setUint32(offset + 4, entry.end + delta);
    }
    return updated;
  }
}

typedef Kf8EditedBody = ({
  Uint8List bytes,
  Map<int, Uint8List> indexes,
  KindleBytePositions positions,
});
typedef _Kf8Slice = ({int owner, Uint8List bytes});
typedef _RelocatedPart = ({List<Uint8List> byOwner, List<int> insertions});

/// The primary flow stores a skeleton followed by its fragments. The reader
/// sees those same bytes in splice order, which can differ from storage order.
final class Kf8RevisionLayout {
  Kf8RevisionLayout._(
    this._primary,
    this._skeletons,
    this._fragments,
    this._navigation,
    this.parts,
    this._links,
  );

  final Uint8List _primary;
  final Kf8RevisionIndex _skeletons;
  final Kf8RevisionIndex? _fragments;
  final KindleNavigationIndexes _navigation;
  final List<Kf8RevisionPart> parts;
  final List<List<Kf8PositionLink>> _links;

  static Kf8RevisionLayout? read(
    kindle.PdbFile file,
    kindle.KindleSection section,
    Uint8List primary,
  ) {
    final skeletonIndex = _presentIndex(section.mobi.skeletonIndex);
    final fragmentIndex = _presentIndex(section.mobi.fragmentIndex);
    if (skeletonIndex == null) {
      if (fragmentIndex != null) throw invalidKf8Index;
      return null;
    }
    final count = section.palmDoc.textRecordCount;
    final skeletons = Kf8RevisionIndex.read(file, skeletonIndex, count, 2048);
    final fragments = fragmentIndex == null
        ? null
        : Kf8RevisionIndex.read(file, fragmentIndex, count, 16384);
    final navigation = KindleNavigationIndexes.read(file, count);
    final tables = [skeletons, ?fragments, ...navigation.tables]
      ..sort((a, b) => a.start.compareTo(b.start));
    for (var i = 1; i < tables.length; i++) {
      if (tables[i].start < tables[i - 1].end) throw invalidKf8Index;
    }
    final rows = fragments?.entries ?? const <kindle.IndxEntry>[];
    final parts = <Kf8RevisionPart>[];
    var fragment = 0;
    var lastEnd = 0;
    for (final (partNumber, row) in skeletons.entries.indexed) {
      final counts = row.tagMap[1];
      final (start, length) = _geometry(row);
      if (row.tagMap.length != 2 ||
          counts == null ||
          counts.isEmpty ||
          counts.any((value) => value != counts.first) ||
          counts.first > 256 ||
          fragment + counts.first > rows.length ||
          start < lastEnd ||
          length == 0 ||
          start + length > primary.length) {
        throw invalidKf8Index;
      }
      final end = fragment + counts.first;
      final part = _readPart(
        primary,
        start,
        length,
        partNumber,
        rows.sublist(fragment, end),
        fragments?.strings ?? const {},
      );
      parts.add(part);
      fragment = end;
      lastEnd = part.rawEnd;
    }
    if (fragment != rows.length) throw invalidKf8Index;
    return Kf8RevisionLayout._(
      primary,
      skeletons,
      fragments,
      navigation,
      parts,
      [for (final part in parts) readKf8PositionLinks(part.displayedBytes)],
    );
  }

  Kf8EditedBody rewrite(Map<int, List<KindleByteEdit>> edits) {
    final planned = [
      for (final (i, part) in parts.indexed)
        part._relocate(edits[i] ?? const []),
    ];
    final positions = _relocatedPositions(edits, planned);
    for (final (i, links) in _links.indexed) {
      final shifted = links
          .map((link) => link.relocate(positions))
          .nonNulls
          .toList();
      if (shifted.isNotEmpty) {
        final combined = [...?edits[i], ...shifted]
          ..sort((a, b) => a.start.compareTo(b.start));
        planned[i] = parts[i]._relocate(combined);
      }
    }
    return _assemble(planned, positions);
  }

  KindleBytePositions _relocatedPositions(
    Map<int, List<KindleByteEdit>> edits,
    List<_RelocatedPart> planned,
  ) {
    final revised = <int>[];
    final absoluteEdits = <KindleByteEdit>[];
    var delta = 0;
    for (final (i, part) in parts.indexed) {
      final plan = planned[i];
      final start = part.rawStart + delta;
      revised.addAll(
        plan.insertions.skip(1).map((position) => start + position),
      );
      final changes = edits[i] ?? const <KindleByteEdit>[];
      for (final change in changes) {
        absoluteEdits.add((
          start: part.rawStart + change.start,
          end: part.rawStart + change.end,
          replacement: change.replacement,
        ));
        delta += change.replacement.length - (change.end - change.start);
      }
    }
    return KindleBytePositions(_primary.length, absoluteEdits, [
      for (final row in _fragments?.entries ?? const <kindle.IndxEntry>[])
        int.parse(latin1.decode(row.name)),
    ], revised);
  }

  Kf8EditedBody _assemble(
    List<_RelocatedPart> planned,
    KindleBytePositions positions,
  ) {
    final result = BytesBuilder(copy: false);
    final revisedSkeletons = <kindle.IndxEntry>[];
    final revisedFragments = <kindle.IndxEntry>[];
    final fragmentRows = _fragments?.entries ?? const <kindle.IndxEntry>[];
    var previousEnd = 0;
    for (final (i, part) in parts.indexed) {
      result.add(Uint8List.sublistView(_primary, previousEnd, part.rawStart));
      final newStart = result.length;
      final (:byOwner, :insertions) = planned[i];
      final skeleton = _skeletons.entries[i];
      revisedSkeletons.add(
        _withGeometry(skeleton, newStart, byOwner.first.length),
      );
      result.add(byOwner.first);
      var fragmentStart = 0;
      for (var owner = 1; owner < byOwner.length; owner++) {
        final row = fragmentRows[revisedFragments.length];
        final absolute = newStart + insertions[owner];
        final name = ascii.encode(
          absolute.toString().padLeft(row.name.length, '0'),
        );
        final fragment = byOwner[owner];
        revisedFragments.add(
          _withGeometry(row, fragmentStart, fragment.length, name),
        );
        result.add(fragment);
        fragmentStart += fragment.length;
      }
      previousEnd = part.rawEnd;
    }
    result.add(Uint8List.sublistView(_primary, previousEnd));
    final fragments = _fragments;
    return (
      bytes: result.takeBytes(),
      indexes: {
        ..._skeletons.rewrite(revisedSkeletons),
        if (fragments != null) ...fragments.rewrite(revisedFragments),
        ..._navigation.relocate(positions),
      },
      positions: positions,
    );
  }
}

int? _presentIndex(int? value) =>
    value == 0 || value == kindle.MobiHeader.unset ? null : value;

Kf8RevisionPart _readPart(
  Uint8List primary,
  int start,
  int length,
  int part,
  List<kindle.IndxEntry> rows,
  Map<int, Uint8List> strings,
) {
  final skeletonEnd = start + length;
  var rawEnd = skeletonEnd;
  final slices = <_Kf8Slice>[
    (owner: 0, bytes: Uint8List.sublistView(primary, start, skeletonEnd)),
  ];
  for (final (i, row) in rows.indexed) {
    final name = latin1.decode(row.name);
    final insertion = _decimalIndex.hasMatch(name) ? int.tryParse(name) : null;
    final (offset, size) = _geometry(row);
    final selectors = row.tagMap[2];
    if (row.tagMap.length != 4 ||
        selectors == null ||
        selectors.length != 1 ||
        !strings.containsKey(selectors.first) ||
        row.tagMap[3]?.singleOrNull != part ||
        row.tagMap[4]?.singleOrNull == null ||
        insertion == null ||
        offset != rawEnd - skeletonEnd ||
        rawEnd + size > primary.length ||
        rawEnd + size - start > 8 << 20) {
      throw invalidKf8Index;
    }
    _insertSlice(slices, insertion - start, (
      owner: i + 1,
      bytes: Uint8List.sublistView(primary, rawEnd, rawEnd + size),
    ));
    rawEnd += size;
  }
  return Kf8RevisionPart._(start, rawEnd, rows.length + 1, slices);
}

final _decimalIndex = RegExp(r'^[0-9]+$');

(int, int) _geometry(kindle.IndxEntry row) {
  final values = row.tagMap[6];
  if (values == null || values.length < 2 || values.length.isOdd) {
    throw invalidKf8Index;
  }
  for (var i = 2; i < values.length; i++) {
    if (values[i] != values[i % 2]) throw invalidKf8Index;
  }
  return (values[0], values[1]);
}

kindle.IndxEntry _withGeometry(
  kindle.IndxEntry row,
  int start,
  int length, [
  Uint8List? name,
]) => kindle.IndxEntry(
  name: name ?? row.name,
  tagMap: {
    ...row.tagMap,
    6: [
      for (var i = 0; i < row.tagMap[6]!.length; i += 2) ...[start, length],
    ],
  },
);

void _insertSlice(List<_Kf8Slice> slices, int offset, _Kf8Slice added) {
  if (offset < 0) throw invalidKf8Index;
  for (var i = 0; i < slices.length; i++) {
    final slice = slices[i];
    final end = slice.bytes.length;
    if (offset > end) {
      offset -= end;
      continue;
    }
    // A damaged index can point into a tag. Readers try to repair these
    // positions heuristically and may pick different insertion points.
    if (_findTagMarker(slices, i, offset, backwards: true) == 0x3c ||
        _findTagMarker(slices, i, offset, backwards: false) == 0x3e) {
      throw invalidKf8Index;
    }
    slices.replaceRange(i, i + 1, [
      if (offset > 0)
        (
          owner: slice.owner,
          bytes: Uint8List.sublistView(slice.bytes, 0, offset),
        ),
      added,
      if (offset < end || end == 0)
        (owner: slice.owner, bytes: Uint8List.sublistView(slice.bytes, offset)),
    ]);
    return;
  }
  throw invalidKf8Index;
}

int? _findTagMarker(
  List<_Kf8Slice> slices,
  int index,
  int offset, {
  required bool backwards,
}) {
  final direction = backwards ? -1 : 1;
  for (var i = index; i >= 0 && i < slices.length; i += direction) {
    final bytes = slices[i].bytes;
    final start = i == index
        ? offset + (backwards ? -1 : 0)
        : backwards
        ? bytes.length - 1
        : 0;
    for (var j = start; j >= 0 && j < bytes.length; j += direction) {
      final value = bytes[j];
      if (value == 0x3c || value == 0x3e) return value;
    }
  }
  return null;
}

final class Kf8RevisionPart {
  Kf8RevisionPart._(this.rawStart, this.rawEnd, this._owners, this._slices);

  final int rawStart;
  final int rawEnd;
  final int _owners;
  final List<_Kf8Slice> _slices;

  Uint8List get displayedBytes {
    final display = BytesBuilder(copy: false);
    for (final piece in _slices) {
      display.add(piece.bytes);
    }
    return display.takeBytes();
  }

  _RelocatedPart _relocate(List<KindleByteEdit> edits) {
    final chunks = List.generate(_owners, (_) => BytesBuilder(copy: false));
    final insertions = List<int>.filled(_owners, -1);
    final updated = _applyEdits(edits);
    for (final (i, slice) in _slices.indexed) {
      final owner = slice.owner;
      if (insertions[owner] == -1) {
        insertions[owner] = chunks
            .take(owner)
            .fold(0, (sum, part) => sum + part.length);
      }
      chunks[owner].add(updated[i]);
    }
    return (
      byOwner: [for (final chunk in chunks) chunk.takeBytes()],
      insertions: insertions,
    );
  }

  List<List<int>> _applyEdits(List<KindleByteEdit> edits) {
    var displayStart = 0;
    var pending = 0;
    final updated = <List<int>>[];
    for (final slice in _slices) {
      final bytes = slice.bytes;
      final end = displayStart + bytes.length;
      if (bytes.isEmpty ||
          pending == edits.length ||
          edits[pending].start >= end) {
        updated.add(bytes);
        displayStart = end;
        continue;
      }
      final result = BytesBuilder(copy: false);
      var offset = 0;
      while (pending < edits.length && edits[pending].start < end) {
        final edit = edits[pending];
        final localStart = math.max(0, edit.start - displayStart);
        result.add(Uint8List.sublistView(bytes, offset, localStart));
        if (edit.start >= displayStart) result.add(edit.replacement);
        offset = math.min(bytes.length, edit.end - displayStart);
        if (edit.end > end) break;
        pending++;
      }
      result.add(Uint8List.sublistView(bytes, offset));
      updated.add(result.takeBytes());
      displayStart = end;
    }
    if (pending == edits.length - 1 &&
        edits.last.start == displayStart &&
        edits.last.end == displayStart) {
      updated.last = [...updated.last, ...edits.last.replacement];
      pending++;
    }
    if (pending != edits.length) throw invalidKf8Index;
    return updated;
  }
}

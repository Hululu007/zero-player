import 'dart:typed_data';

import 'package:kindle_unpack/kindle_unpack.dart' as kindle;

const invalidKf8Index = FormatException('此 Kindle 文件的正文位置或索引无法安全重定位');
const _indexMarker = 0x494e4458;
const _directoryMarker = 0x49445854;

/// Updates an INDX cluster in place in the PDB directory. CNCX strings and
/// the number and order of index records are preserved.
final class Kf8RevisionIndex {
  Kf8RevisionIndex._(
    this.start,
    this._index,
    this._root,
    this._blocks,
    this._ctoc,
  );

  final int start;
  final kindle.IndxData _index;
  final Uint8List _root;
  final List<_IndexRecord> _blocks;
  final List<Uint8List> _ctoc;

  List<kindle.IndxEntry> get entries => _index.entries;
  Map<int, Uint8List> get strings => _index.ctoc;
  int get end => start + 1 + _blocks.length + _ctoc.length;

  static Kf8RevisionIndex read(
    kindle.PdbFile file,
    int index,
    int textRecords,
    int maxEntries,
  ) {
    if (index <= textRecords || index >= file.records.length) {
      throw invalidKf8Index;
    }
    final main = file.records[index].data;
    final header = _indexHeader(main);
    final blocks = header.getUint32(24);
    final count = header.getUint32(36);
    final stringRecords = header.getUint32(52);
    if (count == 0 ||
        count > maxEntries ||
        blocks == 0 ||
        blocks > count ||
        index + 1 + blocks + stringRecords > file.records.length) {
      throw invalidKf8Index;
    }
    final tagStart = header.getUint32(4);
    final tagEnd = tagStart + header.getUint32(tagStart + 4);
    if (tagEnd > main.length || header.getUint32(tagStart + 8) != 1) {
      throw invalidKf8Index;
    }
    final records = <_IndexRecord>[];
    var entriesRead = 0;
    for (var i = 1; i <= blocks; i++) {
      final data = file.records[index + i].data;
      final child = _indexHeader(data);
      final rows = child.getUint32(24);
      entriesRead += rows;
      if (rows == 0 || entriesRead > count) throw invalidKf8Index;
      records.add(_IndexRecord(data, child.getUint32(4), rows));
    }
    final parsed = kindle.IndxData.read(file, index);
    if (entriesRead != count || parsed.entries.length != count) {
      throw invalidKf8Index;
    }
    final cluster = Kf8RevisionIndex._(index, parsed, main, records, [
      for (var i = 0; i < stringRecords; i++)
        file.records[index + blocks + 1 + i].data,
    ]);
    cluster._validateOriginal(tagEnd);
    return cluster;
  }

  void _validateOriginal(int tagEnd) {
    var ordinal = 0;
    final ends = <kindle.IndxEntry>[];
    for (final record in _blocks) {
      final end = ordinal + record.count;
      final rows = entries.sublist(ordinal, end);
      record.requireRows([for (final row in rows) _encode(row)]);
      ends.add(rows.last);
      ordinal = end;
    }
    if (ByteData.sublistView(_root).getUint32(20) != 0) {
      _IndexRecord(_root, tagEnd, _blocks.length).requireRows(_rootRows(ends));
    } else if (_root.getRange(tagEnd, _root.length).any((byte) => byte != 0)) {
      throw invalidKf8Index;
    }
  }

  Map<int, Uint8List> rewrite(List<kindle.IndxEntry> rows) {
    if (rows.length != entries.length) throw invalidKf8Index;
    final output = <int, Uint8List>{};
    final ends = <kindle.IndxEntry>[];
    var ordinal = 0;
    for (final (i, block) in _blocks.indexed) {
      final end = ordinal + block.count;
      final subset = rows.sublist(ordinal, end);
      output[start + 1 + i] = block.write([
        for (final row in subset) _encode(row),
      ]);
      ends.add(subset.last);
      ordinal = end;
    }
    final header = ByteData.sublistView(_root);
    final tagStart = header.getUint32(4);
    output[start] = header.getUint32(20) == 0
        ? _root
        : _IndexRecord(
            _root,
            tagStart + header.getUint32(tagStart + 4),
            _blocks.length,
          ).write(_rootRows(ends));
    for (final (i, strings) in _ctoc.indexed) {
      output[start + 1 + _blocks.length + i] = strings;
    }
    return output;
  }

  List<List<int>> _rootRows(List<kindle.IndxEntry> ends) => [
    for (final (i, row) in ends.indexed)
      [
        row.name.length,
        ...row.name,
        _blocks[i].count >> 8,
        _blocks[i].count & 255,
      ],
  ];

  List<int> _encode(kindle.IndxEntry row) {
    if (row.name.length > 255) throw invalidKf8Index;
    final lengths = <int>[];
    final fields = <int>[];
    final tags = _index.tagx;
    var control = 0;
    for (final tag in tags.take(tags.length - 1)) {
      final values = row.tagMap[tag.tag] ?? const [];
      if (tag.endFlag != 0 ||
          tag.valuesPerEntry == 0 ||
          tag.mask == 0 ||
          values.length % tag.valuesPerEntry != 0) {
        throw invalidKf8Index;
      }
      if (values.isEmpty) continue;
      final width = tag.mask & -tag.mask;
      final limit = tag.mask ~/ width;
      final count = values.length ~/ tag.valuesPerEntry;
      final encoded = [for (final value in values) ..._encodeInteger(value)];
      if (count >= limit && limit > 1) {
        control |= tag.mask;
        lengths.addAll(_encodeInteger(encoded.length));
      } else {
        if (count > limit) throw invalidKf8Index;
        control |= count * width;
      }
      fields.addAll(encoded);
    }
    if (tags.isEmpty || tags.last.endFlag != 1) throw invalidKf8Index;
    return [row.name.length, ...row.name, control, ...lengths, ...fields];
  }
}

ByteData _indexHeader(Uint8List data) {
  if (data.length < 64) throw invalidKf8Index;
  final fields = ByteData.sublistView(data);
  final length = fields.getUint32(4);
  if (fields.getUint32(0) != _indexMarker ||
      length < 64 ||
      length > data.length ||
      fields.getUint32(40) != 0 ||
      fields.getUint32(44) != 0 ||
      fields.getUint32(48) != 0) {
    throw invalidKf8Index;
  }
  return fields;
}

final class _IndexRecord {
  _IndexRecord(this.data, this.headerLength, this.count) {
    final fields = ByteData.sublistView(data);
    _directory = fields.getUint32(20);
    final end = _directory + 4 + count * 2;
    if (_directory < headerLength ||
        end > data.length ||
        fields.getUint32(_directory) != _directoryMarker ||
        data.getRange(end, data.length).any((byte) => byte != 0)) {
      throw invalidKf8Index;
    }
    _positions = [
      for (var i = 0; i < count; i++) fields.getUint16(_directory + 4 + i * 2),
      _directory,
    ];
    if (_positions.first != headerLength) throw invalidKf8Index;
  }

  final Uint8List data;
  final int headerLength;
  final int count;
  late final int _directory;
  late final List<int> _positions;

  void requireRows(List<List<int>> rows) {
    for (final (i, row) in rows.indexed) {
      final start = _positions[i];
      final end = _positions[i + 1];
      final after = start + row.length;
      if (after > end ||
          end - after > (i == count - 1 ? 3 : 0) ||
          row.indexed.any((pair) => data[start + pair.$1] != pair.$2) ||
          data.getRange(after, end).any((byte) => byte != 0)) {
        throw invalidKf8Index;
      }
    }
  }

  Uint8List write(List<List<int>> rows) {
    final bodyEnd = rows.fold(headerLength, (pos, row) => pos + row.length);
    final directory = (bodyEnd + 3) & ~3;
    final length = (directory + 4 + count * 2 + 3) & ~3;
    if (length > 0x10000) throw invalidKf8Index;
    final result = Uint8List(length)..setRange(0, headerLength, data);
    final fields = ByteData.sublistView(result)
      ..setUint32(20, directory)
      ..setUint32(directory, _directoryMarker);
    var offset = headerLength;
    for (final (i, row) in rows.indexed) {
      fields.setUint16(directory + 4 + i * 2, offset);
      result.setRange(offset, offset + row.length, row);
      offset += row.length;
    }
    return result;
  }
}

List<int> _encodeInteger(int value) {
  if (value < 0 || value > 0xffffffff) throw invalidKf8Index;
  final digits = [0x80 | (value & 127)];
  for (var rest = value >>> 7; rest != 0; rest >>>= 7) {
    digits.add(rest & 127);
  }
  return digits.reversed.toList(growable: false);
}

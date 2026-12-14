import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:kindle_unpack/kindle_unpack.dart' as kindle;

const maxKindleTextBytes = 16 << 20;
const _maxCompressedRecord = 64 << 10;
const invalidKindle = FormatException('Kindle 电子书的记录损坏或超过大小限制');
const _windows1252High =
    '€\u0081‚ƒ„…†‡ˆ‰Š‹Œ\u008DŽ\u008F\u0090‘’“”•–—˜™š›œ\u009DžŸ';

kindle.PdbFile kindleSectionRecords(
  kindle.PdbFile file,
  kindle.KindleSection section, {
  kindle.KindleSection? next,
}) {
  final start = section.recordOffset;
  final end = next == null
      ? start + section.recordCount
      : next.recordOffset - 1;
  if (end <= start || end > file.records.length) throw invalidKindle;
  if (start == 0 && end == file.records.length) return file;
  return kindle.PdbFile(
    header: file.header,
    records: file.records.sublist(start, end),
  );
}

String decodeKindleWindows1252(Uint8List bytes) => String.fromCharCodes(
  bytes.map(
    (byte) => byte >= 0x80 && byte < 0xa0
        ? _windows1252High.codeUnitAt(byte - 0x80)
        : byte,
  ),
);

List<int> encodeKindleWindows1252Markup(String text) {
  final output = BytesBuilder();
  for (final rune in text.runes) {
    if (rune < 0x80 || rune >= 0xa0 && rune <= 0xff) {
      output.addByte(rune);
      continue;
    }
    final mapped = _windows1252High.indexOf(String.fromCharCode(rune));
    if (mapped >= 0) {
      output.addByte(0x80 + mapped);
    } else {
      output.add(ascii.encode('&#$rune;'));
    }
  }
  return output.takeBytes();
}

Uint8List decodeKindleText(kindle.PdbFile file, kindle.KindleSection section) {
  final header = section.palmDoc;
  final recordSize = header.maxRecordSize;
  final count = header.textRecordCount;
  if (count <= 0 ||
      count >= file.records.length ||
      count > 8192 ||
      recordSize < 1 ||
      recordSize > 32768 ||
      header.textLength < 1 ||
      header.textLength > maxKindleTextBytes) {
    throw invalidKindle;
  }
  final huffman = header.compression == kindle.CompressionType.huffCdic
      ? _KindleHuffman.read(file, section, recordSize)
      : null;
  final output = BytesBuilder(copy: false);
  final limit = math.min(maxKindleTextBytes, header.textLength + recordSize);
  for (final record in file.records.skip(1).take(count)) {
    if (record.length > _maxCompressedRecord) throw invalidKindle;
    final payload = kindle.stripTrailingDataEntries(
      record.data,
      section.mobi.extraDataFlags,
    );
    final bytes = switch (header.compression) {
      kindle.CompressionType.none => payload,
      kindle.CompressionType.palmDoc => kindle.decompressPalmDoc(payload),
      kindle.CompressionType.huffCdic => huffman!.expand(payload),
    };
    if (bytes.length > recordSize || output.length + bytes.length > limit) {
      throw invalidKindle;
    }
    output.add(bytes);
  }
  if (output.length < header.textLength) throw invalidKindle;
  return output.takeBytes();
}

({int start, int end}) kindleHuffmanRecordRange(
  kindle.PdbFile file,
  kindle.KindleSection section,
) {
  final start = section.mobi.huffmanRecordOffset;
  final count = section.mobi.huffmanRecordCount;
  final end = start + count;
  if (start <= section.palmDoc.textRecordCount ||
      count < 2 ||
      count > 128 ||
      end > file.records.length) {
    throw invalidKindle;
  }
  return (start: start, end: end);
}

/// Decode with limits on each expansion and on retained dictionary phrases.
final class _KindleHuffman {
  _KindleHuffman(this.codes, this.dictionary, this.recordSize);

  factory _KindleHuffman.read(
    kindle.PdbFile file,
    kindle.KindleSection section,
    int recordSize,
  ) {
    final (:start, :end) = kindleHuffmanRecordRange(file, section);
    final dictionaryRecords = [
      for (var i = start + 1; i < end; i++) file.records[i].data,
    ];
    for (final data in dictionaryRecords) {
      if (data.length < 16 || data.length > 256 << 10) throw invalidKindle;
      final header = ByteData.sublistView(data);
      if (header.getUint32(0) != 0x43444943 ||
          header.getUint32(8) > 65536 ||
          header.getUint32(12) > 16) {
        throw invalidKindle;
      }
    }
    return _KindleHuffman(
      kindle.HuffTable.parse(file.records[start].data),
      kindle.CdicTable.parse(dictionaryRecords),
      recordSize,
    );
  }

  final kindle.HuffTable codes;
  final kindle.CdicTable dictionary;
  final int recordSize;
  final _expanding = <int>{};
  int _expandedBytes = 0;

  Uint8List expand(Uint8List data) {
    final output = BytesBuilder(copy: false);
    final end = data.length * 8;
    for (var offset = 0; offset < end;) {
      final code = _peekCode(data, offset);
      final prefix = codes.cache[code >>> 24];
      var width = prefix.codeLen;
      if (!prefix.terminal) {
        while (width < 32 && code < codes.minCode[width]) {
          width++;
        }
      }
      offset += width;
      if (offset > end) break;
      final ceiling = prefix.terminal
          ? prefix.maxCode
          : codes.maxCodeByLen[width];
      if (code > ceiling) throw invalidKindle;
      final index = (ceiling - code) >>> (32 - width);
      final bytes = _phrase(index);
      if (output.length + bytes.length > recordSize) throw invalidKindle;
      output.add(bytes);
    }
    return output.takeBytes();
  }

  Uint8List _phrase(int index) {
    if (index >= dictionary.entries.length) throw invalidKindle;
    final phrase = dictionary.entries[index];
    if (!phrase.precoded) {
      if (_expanding.length >= 32 || !_expanding.add(index)) {
        throw invalidKindle;
      }
      final bytes = expand(phrase.bytes);
      _expanding.remove(index);
      _expandedBytes += bytes.length;
      if (_expandedBytes > maxKindleTextBytes) throw invalidKindle;
      phrase.bytes = bytes;
      phrase.precoded = true;
    }
    return phrase.bytes;
  }

  int _peekCode(Uint8List bytes, int offset) {
    final start = offset ~/ 8;
    var window = 0;
    for (var index = start; index < start + 5; index++) {
      window = (window << 8) | (index < bytes.length ? bytes[index] : 0);
    }
    return (window >>> (8 - offset % 8)) & 0xffffffff;
  }
}

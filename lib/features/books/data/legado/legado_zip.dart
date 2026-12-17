import 'dart:typed_data';

import 'package:archive/archive.dart';

import '../../../../core/network/document_encoding.dart';
import 'legado_encoding.dart';
import 'legado_script_text.dart';

/// Legado passes type=zip bodies to JavaScript as lowercase hexadecimal.
/// The expanded input must also fit the existing QuickJS bridge budget.
const legadoZipLimit = 1024 * 1024;

String legadoZipHex(List<int> bytes) {
  if (bytes.length > legadoZipLimit ||
      bytes.length < 4 ||
      bytes[0] != 0x50 ||
      bytes[1] != 0x4b ||
      bytes[2] != 3 ||
      bytes[3] != 4) {
    throw const FormatException('书源 ZIP 响应无效或超过 1 MiB');
  }
  const hex = '0123456789abcdef';
  final output = Uint8List(bytes.length * 2);
  var i = 0;
  for (final b in bytes) {
    output[i++] = hex.codeUnitAt(b >> 4);
    output[i++] = hex.codeUnitAt(b & 15);
  }
  return String.fromCharCodes(output);
}

bool _entryPath(String value) =>
    value.isNotEmpty &&
    value.length <= 512 &&
    !RegExp(r'[:\\\x00-\x1f\x7f]').hasMatch(value) &&
    !value
        .split('/')
        .any((part) => part.isEmpty || part == '.' || part == '..');

/// A per-evaluation directory. No filesystem, nested extraction or network.
/// Only the requested regular member is decompressed, with CRC validation.
final class LegadoZip {
  static const _maxEntry = 2 * 1024 * 1024;
  int _remaining = _maxEntry * 2;
  int _reads = 0;
  String? _hex;
  final _files = <String, ZipFile>{};

  static void checkOptions(Object? options) {
    if (options is! List ||
        options.length != 3 ||
        options[0] is! String ||
        !_entryPath(options[0]) ||
        options[1] is! String ||
        (options[1] as String).length > 32 ||
        options[2] is! bool) {
      throw const FormatException('ZIP 条目路径或编码无效');
    }
  }

  Object? read(String input, Object? options) {
    checkOptions(options);
    final fields = options as List;
    final binary = fields[2] as bool;
    final charset = (fields[1] as String).trim().toLowerCase().replaceAll(
      '_',
      '-',
    );
    if (++_reads > 32) throw const FormatException('书源 ZIP 读取次数过多');
    try {
      if (_hex != input) _open(input);
      final file = _files[fields.first];
      if (file == null) return binary ? null : '';
      final size = file.uncompressedSize;
      if (size < 0 ||
          size > _maxEntry ||
          size > _remaining ||
          (binary && size > 65535)) {
        throw const FormatException('书源 ZIP 条目过大');
      }
      _remaining -= size;
      final output = OutputMemoryStream(size: size == 0 ? 1 : size);
      file.decompress(output);
      final bytes = output.getBytes();
      if (bytes.length != size || getCrc32(bytes) != file.crc32) {
        throw const FormatException('书源 ZIP 条目校验失败');
      }
      if (binary) return legadoSignedBytes(bytes);
      if (charset.isNotEmpty && !RegExp(r'^[a-z0-9-]+$').hasMatch(charset)) {
        throw const FormatException('书源 ZIP 条目字符集无效');
      }
      return decodeDocumentText(
        bytes,
        contentType: charset.isEmpty ? null : 'text/plain;charset=$charset',
        extraCharsets: legadoCharsets,
      );
    } on FormatException {
      rethrow;
    } on Object {
      throw const FormatException('书源 ZIP 条目无法读取');
    }
  }

  void _open(String input) {
    _files.clear();
    _hex = null;
    if (input.length > 2 * legadoZipLimit ||
        input.length.isOdd ||
        !input.toLowerCase().startsWith('504b0304') ||
        input.contains(RegExp('[^a-fA-F0-9]'))) {
      throw const FormatException('书源 ZIP 数据无效或过大');
    }
    final bytes = Uint8List(input.length ~/ 2);
    int nibble(int c) => c < 58 ? c - 48 : (c | 32) - 87;
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] =
          nibble(input.codeUnitAt(2 * i)) << 4 |
          nibble(input.codeUnitAt(2 * i + 1));
    }
    final zip = ZipDirectory()..read(InputMemoryStream(bytes));
    if (zip.fileHeaders.isEmpty || zip.fileHeaders.length > 1024) {
      throw const FormatException('书源 ZIP 条目数量无效');
    }
    for (final header in zip.fileHeaders) {
      final file = header.file;
      final name = header.filename;
      if (file == null ||
          name != file.filename ||
          (file.flags | header.generalPurposeBitFlag) & 1 != 0 ||
          (header.versionMadeBy >> 8 == 3 &&
              (header.externalFileAttributes >> 16) & 0xf000 == 0xa000) ||
          !const {0, 8}.contains(header.compressionMethod) ||
          file.crc32 != header.crc32 ||
          file.compressedSize != file.length ||
          file.uncompressedSize != header.uncompressedSize ||
          !_entryPath(
            name.endsWith('/') ? name.substring(0, name.length - 1) : name,
          ) ||
          _files.containsKey(name)) {
        throw const FormatException('书源 ZIP 条目不安全、重复或格式不受支持');
      }
      if (!name.endsWith('/')) _files[name] = file;
    }
    _hex = input;
  }
}

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/network/cancellation_token.dart';

typedef BookWorkManifest = ({
  Uint8List bytes,
  String digest,
  int payloadOffset,
  int version,
});

/// The shared envelope for versioned Zero Player work packages.
abstract final class BookWorkFileHeader {
  static const extension = 'zpwork';
  static const length = 45;
  static const _magic = [0x5a, 0x50, 0x57, 0x4f, 0x52, 0x4b, 0x0d, 0x0a];

  static bool _matches(List<int> bytes, Set<int> versions) =>
      bytes.length >= 9 &&
      versions.contains(bytes[8]) &&
      _magic.indexed.every((item) => bytes[item.$1] == item.$2);

  static Future<bool> recognizes(
    File file,
    Set<int> versions,
    CancellationToken token,
  ) async {
    token.check();
    final input = await file.open();
    try {
      final bytes = await input.read(9);
      token.check();
      return _matches(bytes, versions);
    } finally {
      await input.close();
    }
  }

  static Uint8List encode(
    int version,
    List<int> manifest, {
    required int maxBytes,
  }) {
    if (manifest.isEmpty || manifest.length > maxBytes) {
      throw const FormatException('作品清单超过大小限制');
    }
    final header = Uint8List(length);
    header.setRange(0, 8, _magic);
    header[8] = version;
    ByteData.sublistView(header).setUint32(9, manifest.length);
    header.setRange(13, length, sha256.convert(manifest).bytes);
    return header;
  }

  static Future<BookWorkManifest> read(
    RandomAccessFile input,
    Set<int> versions,
    CancellationToken token, {
    required int maxBytes,
  }) async {
    token.check();
    final header = await input.read(length);
    if (header.length != length || !_matches(header, versions)) {
      throw const FormatException('不是受支持的 Zero Player 作品包');
    }
    final size = ByteData.sublistView(header).getUint32(9);
    if (size == 0 || size > maxBytes) throw const FormatException('作品清单大小无效');
    token.check();
    final bytes = await input.read(size);
    final digest = sha256.convert(bytes).toString();
    if (bytes.length != size ||
        digest != Digest(header.sublist(13)).toString()) {
      throw const FormatException('作品清单摘要无效');
    }
    token.check();
    return (
      bytes: bytes,
      digest: digest,
      payloadOffset: length + size,
      version: header[8],
    );
  }
}

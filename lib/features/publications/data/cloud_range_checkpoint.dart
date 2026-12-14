import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../core/network/cancellation_token.dart';
import 'publication_ranges.dart';
import 'publication_space.dart';

/// One bounded, expiring prefix in the app cache. Its header contains hashes
/// and length only. A fresh authorized range probe must recreate the identity.
final class CloudRangeCheckpoint {
  CloudRangeCheckpoint(
    Directory cache,
    String scope, {
    required String etag,
    required this.total,
    required this.chunkBytes,
  }) : _file = File(p.join(cache.path, 'zero-cloud-range-v1')),
       _identity = sha256
           .convert(utf8.encode(jsonEncode([scope, etag, total, chunkBytes])))
           .toString();

  final File _file;
  final String _identity;
  final int total, chunkBytes;
  static const _maxBytes = 64 << 20;
  static const _diskReserve = 16 << 20;
  static const _headerLimit = 512;
  static const _retention = Duration(days: 2);

  int get maxPrefix => min(total - 1, _maxBytes) ~/ chunkBytes * chunkBytes;

  Future<int> restore(
    PublicationRangeWriter writer,
    CancellationToken token,
  ) async {
    final prefix = await _verified(token);
    if (prefix == null) return 0;
    var offset = 0;
    await for (final bytes in _file.openRead(prefix.start, prefix.end)) {
      await writer.write(offset, bytes, token);
      offset += bytes.length;
    }
    if (offset != prefix.end - prefix.start) {
      throw const FileSystemException('网盘下载检查点不完整');
    }
    return offset;
  }

  Future<({int start, int end})?> _verified(CancellationToken token) async {
    try {
      final stat = await _file.stat();
      if (stat.type != FileSystemEntityType.file) return null;
      if (stat.size > _maxBytes + _headerLimit ||
          DateTime.now().difference(stat.modified) > _retention) {
        await _file.delete();
        return null;
      }
      final input = await _file.open();
      final List<int> bytes;
      try {
        bytes = await input.read(min(stat.size, _headerLimit));
      } finally {
        await input.close();
      }
      final newline = bytes.indexOf(10);
      if (newline < 0) return null;
      final header = jsonDecode(utf8.decode(bytes.sublist(0, newline)));
      if (header
          case {
            'identity': final String identity,
            'bytes': final int size,
            'digest': final String digest,
          }
          when identity == _identity &&
              size > 0 &&
              size <= maxPrefix &&
              size % chunkBytes == 0 &&
              stat.size == newline + 1 + size) {
        final start = newline + 1;
        final actual = await sha256
            .bind(
              _file.openRead(start).map((chunk) {
                token.check();
                return chunk;
              }),
            )
            .first;
        if (actual.toString() == digest) return (start: start, end: stat.size);
      }
      return null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> retain(File partial, int size, void Function() authorize) async {
    if (size <= 0 || size > maxPrefix || size % chunkBytes != 0) return;
    authorize();
    if (await publicationDiskFree(_file.parent) < size + _diskReserve) return;
    final staged = File('${_file.path}.tmp');
    try {
      final digest = await sha256.bind(partial.openRead(0, size)).first;
      final output = await staged.open(mode: FileMode.write);
      try {
        await output.writeString(
          '${jsonEncode({'identity': _identity, 'bytes': size, 'digest': digest.toString()})}\n',
        );
        var written = 0;
        await for (final chunk in partial.openRead(0, size)) {
          authorize();
          await output.writeFrom(chunk);
          written += chunk.length;
        }
        if (written != size) throw const FileSystemException('网盘下载检查点不完整');
        await output.flush();
      } finally {
        await output.close();
      }
      authorize();
      await staged.rename(_file.path);
    } finally {
      if (await staged.exists()) await staged.delete();
    }
  }

  Future<void> clear() async {
    if (await _file.exists()) await _file.delete();
  }
}

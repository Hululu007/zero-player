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
    token.check();
    var offset = 0;
    var writing = false;
    try {
      if (await FileSystemEntity.type(_file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return 0;
      }
      final stat = await _file.stat();
      if (stat.size > _maxBytes + _headerLimit ||
          DateTime.now().difference(stat.modified) > _retention) {
        await _file.delete();
        return 0;
      }
      final input = await _file.open();
      try {
        final bytes = await input.read(min(stat.size, _headerLimit));
        final newline = bytes.indexOf(10);
        if (newline < 0) return 0;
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
          // Hash the exact bytes written, without reopening a replaceable cache path.
          await input.setPosition(newline + 1);
          Stream<List<int>> copy() async* {
            while (offset < size) {
              token.check();
              final chunk = await input.read(min(64 << 10, size - offset));
              if (chunk.isEmpty) break;
              writing = true;
              await writer.write(offset, chunk, token);
              writing = false;
              offset += chunk.length;
              yield chunk;
            }
          }

          final actual = await sha256.bind(copy()).first;
          token.check();
          if (offset == size && actual.toString() == digest) return offset;
        }
      } finally {
        await input.close();
      }
    } on FileSystemException {
      if (writing) rethrow;
      // Cache eviction during restore is equivalent to a miss.
    } on FormatException {
      if (writing) rethrow;
    }
    if (offset > 0) await writer.file.truncate(0);
    return 0;
  }

  Future<void> retain(File partial, int size, void Function() authorize) async {
    if (size <= 0 || size > maxPrefix || size % chunkBytes != 0) return;
    authorize();
    if (await publicationDiskFree(_file.parent) < size + _diskReserve) return;
    final staging = await _file.parent.createTemp('zero-cloud-checkpoint-');
    final staged = File(p.join(staging.path, 'prefix'));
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
      await staging.delete();
    }
  }

  Future<void> clear() async {
    if (await _file.exists()) await _file.delete();
  }
}

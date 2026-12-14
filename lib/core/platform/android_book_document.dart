import 'dart:async';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../network/cancellation_token.dart';

enum AndroidBookSelection { publication, publicationBackup, local }

/// Provides the name and a bounded stream from one user-selected content URI.
final class AndroidBookDocument {
  const AndroidBookDocument._(this._id, this.name, this.size);

  static const _channel = MethodChannel('zero_player/publications_files');
  static var _nextId = 0;

  final String _id;
  final String name;
  final int? size;

  Future<Uint8List?> readChunk() =>
      _channel.invokeMethod<Uint8List>('read', _id);

  static Future<int?> cacheAvailableBytes() =>
      _channel.invokeMethod<int>('cacheAvailableBytes');

  static Future<T?> use<T>(
    AndroidBookSelection selection,
    CancellationToken token,
    Future<T> Function(AndroidBookDocument) read, {
    String? owner,
    String? originalFormat,
  }) async {
    token.check();
    final id = owner ?? 'local-book-${++_nextId}';
    Future<void> release() =>
        _channel.invokeMethod<void>('release', id).catchError((Object _) {});
    final unlisten = token.listen(() => unawaited(release()));
    try {
      final picked = await _channel.invokeMapMethod<String, Object?>('choose', {
        'id': id,
        'backup': selection == AndroidBookSelection.publicationBackup,
        if (selection == AndroidBookSelection.local) ...{
          'local': true,
          'originalFormat': ?originalFormat,
        },
      });
      token.check();
      if (picked == null) return null;
      final rawName = picked['name'] as String? ?? '';
      final name = p.posix.basename(rawName.replaceAll('\\', '/'));
      return await read(
        AndroidBookDocument._(id, name, picked['size'] as int?),
      );
    } finally {
      unlisten();
      await release();
    }
  }
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Keeps a small local ring of failure types and application stack locations.
final class LocalErrorLog {
  LocalErrorLog._();

  static File? _file;
  static final _records = <Map<String, Object>>[];
  static final _frame = RegExp(
    r'package:zero_player/[a-zA-Z0-9_/.]+:[0-9]+(?::[0-9]+)?',
  );
  static final _errorType = RegExp(r'^[A-Za-z_][A-Za-z0-9_]{0,79}$');
  static const _origins = {'flutter', 'dart', 'video-open', 'video-close'};
  static const _capacity = 32;

  static void attach(File file) {
    if (_file?.path == file.path) return;
    if (_file != null) _records.clear();
    _file = file;
    try {
      if (file.existsSync() && file.lengthSync() <= 128 * 1024) {
        final contents = jsonDecode(file.readAsStringSync());
        if (contents is List) {
          _records.insertAll(0, contents.map(_readRecord).nonNulls);
        }
      }
    } on Exception {
      // A damaged prior log never prevents startup.
    }
    _trim();
    if (_records.isNotEmpty) _save();
  }

  static Map<String, Object>? _readRecord(Object? value) {
    if (value case {
      'time': final int time,
      'origin': final String origin,
      'type': final String type,
      'frames': final List frames,
    } when time >= 0) {
      return {
        'time': time,
        'origin': _safeOrigin(origin),
        'type': _safeType(type),
        'frames': frames
            .whereType<String>()
            .where((frame) => _frame.firstMatch(frame)?.group(0) == frame)
            .take(12)
            .toList(),
      };
    }
    return null;
  }

  static String _safeOrigin(String origin) =>
      _origins.contains(origin) ? origin : 'other';

  static String _safeType(String type) =>
      _errorType.hasMatch(type) ? type : 'Other';

  static void record(String origin, Object error, StackTrace? stack) {
    final frames = _frame
        .allMatches(stack?.toString() ?? '')
        .take(12)
        .map((match) => match.group(0)!)
        .toList();
    final type = _safeType(error.runtimeType.toString());
    final source = _safeOrigin(origin);
    final last = _records.lastOrNull;
    if (last != null &&
        last['type'] == type &&
        last['origin'] == source &&
        last['frames'] is List &&
        listEquals(last['frames'] as List, frames) &&
        last['time'] is int &&
        DateTime.now().millisecondsSinceEpoch - (last['time'] as int) < 1000) {
      return;
    }
    _records.add({
      'time': DateTime.now().millisecondsSinceEpoch,
      'origin': source,
      'type': type,
      'frames': frames,
    });
    _trim();
    _save();
  }

  static String report() =>
      const JsonEncoder.withIndent('  ').convert(_records);

  static void _trim() {
    if (_records.length > _capacity) {
      _records.removeRange(0, _records.length - _capacity);
    }
  }

  static void _save() {
    try {
      _file?.writeAsStringSync(jsonEncode(_records), flush: true);
    } on FileSystemException {
      // Error reporting must remain non-fatal.
    }
  }
}

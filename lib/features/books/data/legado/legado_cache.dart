import 'dart:convert';

import '../../domain/legado_source.dart';

abstract interface class LegadoCacheStorage {
  Future<String?> load();
  Future<void> save(String data, void Function() check);
}

typedef _Entry = ({int deadline, String json});

// One copy per evaluation. A network miss causes the entire evaluation to
// replay from the same snapshot. Only a successful evaluation publishes data.
final class LegadoCacheFrame {
  LegadoCacheFrame._(this.sequence, this._data, this.now);
  final int sequence, now;
  final Map<String, _Entry> _data;
  final _changed = <String>{};
  static const _maxEntries = 128;
  static const _maxChars = 256 * 1024;
  static final _badKey = RegExp(r'[\x00-\x1f\x7f]');

  static bool _validKey(String key) =>
      key.isNotEmpty && key.length <= 256 && !_badKey.hasMatch(key);

  static bool _expired(_Entry entry, int now) =>
      entry.deadline != 0 && entry.deadline <= now;

  static void _trim(Map<String, _Entry> data) {
    final options = data.keys.where((k) => k.startsWith('i')).toList();
    for (final key in options.take(
      options.length > 24 ? options.length - 24 : 0,
    )) {
      data.remove(key);
    }
    var length = data.values.fold(0, (sum, entry) => sum + entry.json.length);
    while (data.length > _maxEntries || length > _maxChars) {
      length -= data.remove(data.keys.first)!.json.length;
    }
  }

  Object? _read(String key) {
    final entry = _data[key];
    return entry == null || _expired(entry, now)
        ? null
        : jsonDecode(entry.json);
  }

  void _replace(String key, _Entry? entry) {
    if (_changed.length >= 256 && !_changed.contains(key)) {
      throw const FormatException('书源单次缓存写入超过限制');
    }
    _changed.add(key);
    _data.remove(key);
    if (entry != null) _data[key] = entry;
    _trim(_data);
  }

  String? _string(String key, bool diskOnly) {
    if (!diskOnly) {
      final memory = _read('m$key');
      if (memory is String) return memory;
    }
    final value = _read('s$key');
    return value is String ? value : null;
  }

  // IDs always come from the host's current Book, never from script input.
  String? bookValue(String bookId, String field) =>
      _read('b$bookId.$field') as String?;

  void saveBookValue(String bookId, String field, Object? value) {
    final limit = field == 'intro' ? 128 * 1024 : 4096;
    if ((field != 'intro' && field != 'custom') ||
        value != null &&
            (value is! String ||
                value.length > limit ||
                value.contains('\x00'))) {
      throw const FormatException('书籍自定义数据无效或过长');
    }
    if (bookValue(bookId, field) == value) return;
    _replace(
      'b$bookId.$field',
      value == null ? null : (deadline: 0, json: jsonEncode(value)),
    );
  }

  bool refreshExplore = false;

  Map<String, String> get info => {
    for (final key in _data.keys)
      if (key.startsWith('i') &&
          LegadoExploreChoice.text(key.substring(1)) != null)
        if (_read(key) case String value)
          if (LegadoExploreChoice.text(value) != null) key.substring(1): value,
  };

  bool saveChoices(Object? raw) {
    if (raw is! Map || raw.length > 40) throw const FormatException('发现筛选项过多');
    var changed = false;
    for (final pair in raw.entries) {
      final title = LegadoExploreChoice.text(pair.key);
      final value = LegadoExploreChoice.text(pair.value);
      if (title == null ||
          value == null ||
          const {
            'save',
            '__proto__',
            'prototype',
            'constructor',
          }.contains(title)) {
        continue;
      }
      if (_read('i$title') == value) continue;
      _replace('i$title', (deadline: 0, json: jsonEncode(value)));
      changed = true;
    }
    return changed;
  }

  Object? invoke(String op, Object? args) {
    if (args is! List ||
        args.isEmpty ||
        args[0] is! String ||
        !_validKey(args[0] as String)) {
      throw const FormatException('书源缓存键无效');
    }
    final key = args[0] as String;
    switch (op) {
      case 'get':
        return _string(key, args.length > 1 && args[1] == true);
      case 'getFile':
        return _read('f$key');
      case 'getFromMemory':
        return _read('m$key');
      case 'getInt':
      case 'getLong':
      case 'getFloat':
      case 'getDouble':
        final integer = op == 'getInt' || op == 'getLong';
        final memory = _read('m$key');
        final raw = (integer ? memory is int : memory is num)
            ? '$memory'
            : _string(key, true);
        if (raw == null) return null;
        if (integer) {
          final number = int.tryParse(raw, radix: 10);
          if (number == null ||
              op == 'getInt' && number.toSigned(32) != number) {
            return null;
          }
          return number;
        }
        final number = double.tryParse(raw);
        return number != null && number.isFinite ? number : null;
      case 'delete':
        for (final prefix in ['m', 's', 'f']) {
          _replace('$prefix$key', null);
        }
        return null;
      case 'deleteMemory':
        _replace('m$key', null);
        return null;
      case 'putMemory':
      case 'putFile':
      case 'put':
        if (args.length != 3 ||
            args[2] is! int ||
            (args[2] as int).abs() > 2147483647 ||
            op != 'putMemory' && args[1] is! String) {
          throw const FormatException('书源缓存参数无效');
        }
        final seconds = args[2] as int;
        final json = jsonEncode(args[1]);
        if (json.length > 128 * 1024) throw const FormatException('书源缓存单项过大');
        final entry = (
          deadline: seconds == 0 ? 0 : now + 1000 * seconds,
          json: json,
        );
        if (op == 'put') {
          _replace('s$key', seconds < 0 ? null : entry);
          _replace('m$key', seconds == 0 ? entry : null);
        } else {
          _replace(
            op == 'putFile' ? 'f$key' : 'm$key',
            seconds < 0 ? null : entry,
          );
        }
        return null;
    }
    throw const FormatException('未支持的书源缓存操作');
  }
}

final class LegadoCache {
  LegadoCache([this.storage]);
  final LegadoCacheStorage? storage;
  final _data = <String, _Entry>{};
  final _versions = <String, int>{};
  int _sequence = 0, _floor = 0;
  Future<void>? _loading;
  Future<void> _writes = Future.value();

  Future<void> _restore() async {
    final data = await storage?.load();
    if (data == null || data.length > 1024 * 1024) return;
    try {
      final items = jsonDecode(data);
      if (items is! Map || items.length > LegadoCacheFrame._maxEntries) return;
      for (final pair in items.entries) {
        final key = pair.key as String;
        if (key.length < 2 ||
            !'sfib'.contains(key[0]) ||
            !LegadoCacheFrame._validKey(key.substring(1))) {
          continue;
        }
        if (pair.value case [int deadline, String value]) {
          if (value.length <= 128 * 1024) {
            _data[key] = (deadline: deadline, json: jsonEncode(value));
          }
        }
      }
      LegadoCacheFrame._trim(_data);
    } on FormatException {
      _data.clear();
    }
  }

  Future<LegadoCacheFrame> begin({int? now}) async {
    await (_loading ??= _restore());
    final time = now ?? DateTime.now().millisecondsSinceEpoch;
    _data.removeWhere((_, v) => LegadoCacheFrame._expired(v, time));
    return LegadoCacheFrame._(++_sequence, Map.of(_data), time);
  }

  Future<void> commit(LegadoCacheFrame frame, void Function() check) async {
    if (frame._changed.isEmpty) return;
    final before = _writes;
    final operation = () async {
      await before;
      check();
      if (frame.sequence <= _floor) return;
      final next = Map.of(_data);
      final changed = <String>[];
      for (final key in frame._changed) {
        if ((_versions[key] ?? 0) >= frame.sequence) continue;
        changed.add(key);
        next.remove(key);
        final item = frame._data[key];
        if (item != null) next[key] = item;
      }
      if (changed.isEmpty) return;
      LegadoCacheFrame._trim(next);
      if (storage != null &&
          (changed.any((k) => !k.startsWith('m')) ||
              _data.keys.any(
                (k) => !k.startsWith('m') && !next.containsKey(k),
              ))) {
        final encoded = jsonEncode({
          for (final pair in next.entries)
            if (!pair.key.startsWith('m'))
              pair.key: [pair.value.deadline, jsonDecode(pair.value.json)],
        });
        await storage!.save(encoded, check);
      }
      check();
      _data
        ..clear()
        ..addAll(next);
      for (final key in changed) {
        _versions[key] = frame.sequence;
      }
      if (_versions.length > 512) {
        _floor = _sequence;
        _versions.clear();
      }
    }();
    _writes = operation.catchError((Object _) {});
    await operation;
  }
}

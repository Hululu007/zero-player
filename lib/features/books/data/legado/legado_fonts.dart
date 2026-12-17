import 'dart:convert';

import 'legado_script.dart';
import 'legado_script_text.dart';
import 'legado_ttf.dart';

/// Handles and decoded outlines are confined to one worker job.
final class LegadoFonts {
  final _fonts = <LegadoTtf>[];
  final _cache = <String, int>{};
  int _remaining = 2 * LegadoTtf.byteLimit;

  Object? invoke(
    String operation,
    Object? args,
    Map<String, String> documents,
  ) {
    if (args is! List || args.length < 2) throw const FormatException('字体参数无效');
    if (operation == 'open') {
      Object? data = args[0];
      final cache = args[1] == true;
      if (data is String &&
          RegExp(r'^https?://', caseSensitive: false).hasMatch(data)) {
        if (data.length > 2048 || RegExp(r'[\x00-\x20\\#]').hasMatch(data)) {
          throw const FormatException('书源字体地址无效');
        }
        final pending = LegadoNeedsDocument(data, 'font');
        data = documents[pending.key] ?? (throw pending);
      }
      if (cache && data is String && _cache.containsKey(data)) {
        return _cache[data];
      }
      if (_fonts.length >= 4) throw const FormatException('单页字体数量过多');
      try {
        final List<int> bytes;
        if (data is String) {
          if (data.length > 1500000) return null;
          final raw = data.replaceFirst(
            RegExp(r'^data:[^,]{0,80};base64,', caseSensitive: false),
            '',
          );
          bytes = base64.decode(raw.replaceAll(RegExp(r'\s+'), ''));
        } else if (data is List) {
          bytes = legadoByteList(data);
        } else {
          return null;
        }
        _remaining -= bytes.length;
        if (_remaining < 0) return null;
        final font = LegadoTtf(bytes);
        final id = _fonts.length;
        _fonts.add(font);
        if (cache && data is String) _cache[data] = id;
        return id;
      } on FormatException {
        return null;
      }
    }
    LegadoTtf load(Object? id) {
      if (id is! int || id < 0 || id >= _fonts.length) {
        throw const FormatException('字体句柄失效');
      }
      return _fonts[id];
    }

    final font = load(args[0]);
    final value = args[1];
    if (operation == 'replace' && args.length == 4 && args[2] is String) {
      final text = args[2] as String;
      try {
        return font.replace(text, load(value), args[3] == true);
      } on FormatException {
        return text;
      }
    }
    if (operation == 'unicode') {
      return value is String ? font.unicode(value) : 0;
    }
    if (value is! int || value < 0 || value > 0x10ffff) {
      throw const FormatException('字体索引无效');
    }
    return switch (operation) {
      'glyph' => font.glyphId(value),
      'shape' => font.shape(value),
      'byId' => font.byId(value),
      'blank' => LegadoTtf.isBlank(value),
      _ => throw const FormatException('不支持的字体方法'),
    };
  }
}

import 'dart:convert';

import 'package:enough_convert/gbk.dart';

import 'legado_encoding.dart';

/// Load each direction independently. Inverting a Chinese character table
/// would choose the wrong variant for many-to-one mappings.
final class LegadoHanText {
  LegadoHanText(this._tables);

  final (String, String) _tables;
  late final _simple = _read(_tables.$1);
  late final _traditional = _read(_tables.$2);

  static Map<int, int> _read(String table) {
    if (table.isEmpty) throw const FormatException('书源缺少繁简转换表');
    return {
      for (final line in const LineSplitter().convert(table))
        if (!line.startsWith('#') && line.runes.length == 2)
          line.runes.first: line.runes.last,
    };
  }

  String convert(String input, {required bool traditional}) {
    final mapping = traditional ? _traditional : _simple;
    return String.fromCharCodes(input.runes.map((r) => mapping[r] ?? r));
  }
}

final _chapter = RegExp(r'第\s*([0-9０-９零〇一二两兩三四五六七八九十百千万萬亿億]{1,20})\s*章');
const _numbers = '零一二三四五六七八九';
const _units = {
  '十': 10,
  '百': 100,
  '千': 1000,
  '万': 10000,
  '萬': 10000,
  '亿': 100000000,
  '億': 100000000,
};

String legadoChapterNumber(String input) {
  final match = _chapter.firstMatch(input);
  if (match == null) return input;
  var total = 0, section = 0, digits = 0;
  for (final char in match[1]!.split('')) {
    final unit = _units[char];
    if (unit == null) {
      final digit = switch (char) {
        '〇' => 0,
        '两' || '兩' => 2,
        _ =>
          int.tryParse(char) ??
              (char.codeUnitAt(0) >= 0xff10
                  ? char.codeUnitAt(0) - 0xff10
                  : _numbers.indexOf(char)),
      };
      digits = digits * 10 + digit;
    } else {
      if (unit < 10000) {
        section += (digits == 0 ? 1 : digits) * unit;
      } else {
        total += (section + digits) * unit;
        section = 0;
      }
      digits = 0;
    }
    if (digits > 999999999999) return input;
  }
  return '第${total + section + digits}章';
}

Encoding _encoding(Object? name) => switch (name.toString().toLowerCase()) {
  'utf-8' || 'utf8' => utf8,
  'gbk' || 'gb2312' || 'gb-2312' || 'gb18030' || 'cp936' => gbk,
  'ascii' => ascii,
  'latin1' || 'iso-8859-1' => latin1,
  _ =>
    legadoCharsets[name.toString().toLowerCase().replaceAll('_', '-')] ??
        (throw const FormatException('Legado 脚本使用未支持的字符集')),
};

String legadoByteText(List<int> bytes, Object? encoding) {
  final codec = _encoding(encoding);
  return codec == utf8
      ? utf8.decode(bytes, allowMalformed: true)
      : codec.decode(bytes);
}

String _formEncode(String value, Object? name) {
  final buffer = StringBuffer();
  for (final byte in _encoding(name).encode(value)) {
    if ((byte >= 48 && byte <= 57) ||
        (byte >= 65 && byte <= 90) ||
        (byte >= 97 && byte <= 122) ||
        const {42, 45, 46, 95}.contains(byte)) {
      buffer.writeCharCode(byte);
    } else if (byte == 32) {
      buffer.write('+');
    } else {
      buffer.write('%${byte.toRadixString(16).padLeft(2, '0').toUpperCase()}');
    }
    if (buffer.length > 3 * 1024 * 1024) {
      throw const FormatException('Legado 脚本编码结果过长');
    }
  }
  return buffer.toString();
}

List<int> legadoHexBytes(String input) {
  final text = input.replaceAll(RegExp(r'\s+'), '');
  if (text.length.isOdd) throw const FormatException('Legado 脚本的十六进制数据无效');
  return [
    for (var i = 0; i < text.length; i += 2)
      int.parse(text.substring(i, i + 2), radix: 16),
  ];
}

List<int> legadoSignedBytes(List<int> bytes) {
  if (bytes.length > 65535) throw const FormatException('Legado 脚本字节数组过长');
  return bytes.map((b) => b.toSigned(8)).toList();
}

List<int> legadoByteList(Object? option) {
  if (option is! List ||
      option.length > 65535 ||
      option.any((b) => b is! int || b < -128 || b > 255)) {
    throw const FormatException('Legado 脚本字节数组无效');
  }
  return option.cast<int>().map((b) => b & 255).toList();
}

Object? legadoScriptText(String method, String value, Object? option) {
  switch (method) {
    case 'number':
      return legadoChapterNumber(value);
    case 'encode':
      return _formEncode(value, option);
    case 'decode':
      return Uri.decodeQueryComponent(value, encoding: _encoding(option));
    case 'strToBytes':
      return legadoSignedBytes(_encoding(option).encode(value));
    case 'bytesToStr':
      return legadoByteText(legadoByteList(option), value);
    case 'base64Encode':
      final flags = option is int ? option : 2;
      final encoded = (flags & 8 == 0 ? base64 : base64Url).encode(
        utf8.encode(value),
      );
      return flags & 1 == 0 ? encoded : encoded.replaceAll('=', '');
    case 'base64Decode':
    case 'base64Bytes':
      final bytes = base64.decode(value.replaceAll(RegExp(r'\s+'), ''));
      if (method == 'base64Bytes') return legadoSignedBytes(bytes);
      return legadoByteText(bytes, option is String ? option : 'utf-8');
    case 'hexDecode':
      return legadoByteText(legadoHexBytes(value), 'utf-8');
    case 'hexBytes':
      return legadoSignedBytes(legadoHexBytes(value));
    default:
      throw const FormatException('Legado 脚本辅助接口无效');
  }
}

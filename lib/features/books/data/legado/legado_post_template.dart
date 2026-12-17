part of 'legado_request.dart';

final _postMethod = RegExp(
  r'''(?:^|[,{])\s*["']?method["']?\s*:\s*["']post["']''',
  caseSensitive: false,
);
final _slot = RegExp(r'\{\{_zp(Arg|Bare)(\d+)\}\}');

/// Record substitutions in source order, but decode the request's structure
/// before inserting any row data. An ID containing '&' or a quote must not
/// create a second field, header, or script. Bare numeric IDs retain their
/// JSON type. Quoted IDs (including leading zeros) remain strings.
String? renderLegadoPostTemplate(
  String rule,
  RegExp tokens,
  String Function(Match) resolve,
) {
  final split = rule.indexOf(_optionsStart);
  if (split < 1 || !_postMethod.hasMatch(rule.substring(split))) return null;
  final options = rule.substring(split + 1);
  if (!tokens.hasMatch(options)) return null;
  if (_slot.hasMatch(options)) throw const FormatException('请求模板变量冲突');
  final address = rule.substring(0, split).replaceAllMapped(tokens, resolve);
  final values = <String>[];
  final original = <String>[];
  final masked = options.replaceAllMapped(tokens, (m) {
    original.add(m[0]!);
    values.add(resolve(m));
    return '{{_zpArg${values.length - 1}}}';
  });
  Object? decode(String input) => _decodeOptions(
    input.replaceAllMapped(
      _tokens,
      (m) => m[1] == null
          ? m[0]!
          : jsonEncode(m[0]!.replaceFirst('_zpArg', '_zpBare')),
    ),
  );
  final data = decode(masked);
  if (data is! Map || '${data['method']}'.toUpperCase() != 'POST') {
    throw const FormatException('Legado POST 请求选项无效');
  }
  final (_, encoding) = _requestCharset(data);
  int index(Match m) {
    final i = int.tryParse(m[2]!);
    if (i == null || i >= values.length) {
      throw const FormatException('无效的请求模板位置');
    }
    return i;
  }

  String fill(String input, {bool form = false}) =>
      input.replaceAllMapped(_slot, (m) {
        final i = index(m);
        final value = values[i];
        if (!form) return value;
        if (RegExp(
              r'^\{\{\s*(?:java\.encodeURI|encodeURIComponent)\(',
            ).hasMatch(original[i]) &&
            !value.contains(RegExp(r'[&=]'))) {
          return value;
        }
        return encodeDocumentComponent(value, encoding);
      });
  Object? insert(Object? item, int depth) {
    if (depth > 12) throw const FormatException('Legado 请求体嵌套过深');
    if (item is Map) {
      return {
        for (final e in item.entries)
          fill(e.key as String): insert(e.value, depth + 1),
      };
    }
    if (item is List) {
      return [for (final child in item) insert(child, depth + 1)];
    }
    if (item is! String) return item;
    final match = _slot.firstMatch(item);
    if (match == null) return item;
    if (match[1] == 'Bare' && match.start == 0 && match.end == item.length) {
      final value = values[index(match)];
      if (RegExp(r'^-?(?:0|[1-9]\d*)$').hasMatch(value)) {
        return int.tryParse(value) ?? value;
      }
      if (value == 'true' || value == 'false') return value == 'true';
    }
    return fill(item);
  }

  var body = data.remove('body');
  var computed = false;
  if (body is String) {
    final raw = body.trimLeft();
    if (raw.startsWith('[') || raw.startsWith('{') && !raw.startsWith('{{')) {
      body = decode(raw);
    } else {
      final slot = _slot.firstMatch(raw);
      if (slot != null &&
          slot.start == 0 &&
          slot.end == raw.length &&
          RegExp(
            r'^\{\{\s*JSON\.stringify\(',
          ).hasMatch(original[index(slot)])) {
        computed = true;
        body = jsonDecode(values[index(slot)]);
        if (body is! Map && body is! List) {
          throw const FormatException('请求体表达式应返回 JSON 对象或数组');
        }
      } else {
        body = fill(body, form: true);
      }
    }
  }
  final rendered = insert(data, 0) as Map;
  if (body is Map || body is List) {
    if (!computed) body = insert(body, 0);
    if (_containsTemplate(body!)) rendered['_zpLiteral'] = true;
  }
  rendered['body'] = body;
  return '$address,${jsonEncode(rendered)}';
}

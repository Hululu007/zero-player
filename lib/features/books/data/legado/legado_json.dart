import 'package:json_path/json_path.dart';

final _prefix = RegExp(r'^@json:', caseSensitive: false);
final _method = RegExp(r'\.(length|size|first|last|keys)\(\)$');
final _number = RegExp(r'\.(-?(?:0|[1-9]\d*))(?=[.\[]|$)');
final _name = RegExp(r'[a-zA-Z_\u0080-\uffff]');

// An invalid alternate selector is a miss, not a reason to discard the
// entire row. Distinguish this case from a script or request guard failing.
final class LegadoJsonSyntax extends FormatException {
  const LegadoJsonSyntax() : super('Legado JSON 路径格式无效');
}

String _normalize(String raw) {
  var path = raw.replaceFirst(_prefix, '').trim();
  if (!path.startsWith(r'$')) {
    path = path.startsWith('[') || path.startsWith('.')
        ? '\$$path'
        : '\$.$path';
  }
  if (path == r'$.') return r'$';
  // Do not change decimal numbers in filters or punctuation in quoted keys.
  final result = StringBuffer();
  String? quote;
  var depth = 0;
  for (var i = 0; i < path.length; i++) {
    final c = path[i];
    if (quote != null) {
      result.write(c);
      if (c == r'\' && i + 1 < path.length) {
        result.write(path[++i]);
      } else if (c == quote) {
        quote = null;
      }
      continue;
    }
    if (c == '"' || c == "'") quote = c;
    if (c == '[') depth++;
    if (c == ']') depth--;
    if (depth == 0 && c == '.') {
      // Old exports use $.books.[0], but $..[?()] is a recursive filter.
      if (path.startsWith('.[', i) && path[i - 1] != '.') continue;
      final key = _number.matchAsPrefix(path, i);
      if (key != null) {
        final n = key[1]!;
        if (path[i - 1] == '.') result.write('.');
        result.write("['$n',$n]");
        i = key.end - 1;
        continue;
      }
    }
    result.write(c);
    if (c == ']' &&
        depth == 0 &&
        i + 1 < path.length &&
        _name.hasMatch(path[i + 1])) {
      result.write('.');
    }
  }
  return result.toString();
}

typedef _Query = ({JsonPath path, String? method});

/// A directory can apply the same name and URL expressions thousands of times.
final class LegadoJsonPaths {
  final _compiled = <String, _Query>{};

  _Query _compile(String rule) {
    var normalized = _normalize(rule);
    final suffix = _method.firstMatch(normalized);
    if (suffix != null) normalized = normalized.substring(0, suffix.start);
    try {
      return (path: JsonPath(normalized), method: suffix?[1]);
    } on FormatException {
      throw const LegadoJsonSyntax();
    }
  }

  _Query _query(String rule) {
    final query = _compiled[rule] ?? _compile(rule);
    if (rule.length <= 1024 && _compiled.length < 96) _compiled[rule] = query;
    return query;
  }

  // Jayway read() preserves a selected array, even when it has a single
  // member. Wildcards, filters, unions and recursive paths also return lists.
  static final _segments = RegExp(
    r"""'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|(\.\.|[*?:,])""",
  );

  Object? readObject(String rule, Object? data, int limit) {
    final query = _query(rule);
    if (query.method != null) {
      final values = read(rule, data, limit);
      return query.method == 'keys' ? values.toList() : values.firstOrNull;
    }
    final matches = query.path.readValues(data).take(limit + 1).toList();
    final plural = _segments
        .allMatches(rule.replaceFirst(_prefix, ''))
        .any((m) => m[1] != null);
    final result = plural || matches.length > 1 ? matches : matches.firstOrNull;
    if (result is List && result.length > limit) {
      throw const FormatException('Legado 脚本 JSON 列表过长');
    }
    return result;
  }

  Iterable<Object?> read(String rule, Object? data, int limit) {
    final query = _query(rule);
    final matches = query.path.readValues(data).take(limit);
    if (query.method == null) {
      return matches.expand((v) => v is List ? v : [v]).take(limit);
    }
    final values = matches.toList();
    final target = values.length == 1 ? values.first : values;
    return switch (query.method) {
      'keys' when target is Map => target.keys.take(limit),
      'length' || 'size' => switch (target) {
        List v => [v.length],
        String v => [v.length],
        Map v => [v.length],
        _ => const [],
      },
      'first' when target is List => target.take(1),
      'last' when target is List && target.isNotEmpty => [target.last],
      _ => const [],
    };
  }
}

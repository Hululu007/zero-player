import 'dart:convert';

import 'package:json_path/json_path.dart';

import 'legado_regex.dart';
import 'legado_rule_tokens.dart';

part 'legado_json_filters.dart';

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

typedef _Query = ({
  JsonPath path,
  String? method,
  bool plural,
  _Projection? projection,
  _FilterStep? filter,
});

// Jayway combines a final selection of named properties into a map.
// Numeric unions, ranges, and properties followed by more path segments
// are ordinary JSONPath operations.
final class _Projection {
  _Projection(this.prefix, this.parent, this.keys, this.recursive);
  final String prefix;
  final JsonPath parent;
  final Set<String> keys;
  final bool recursive;

  static const _key = r'''(?:'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*")''';
  static final _suffix = RegExp(
    r'\[\s*' + _key + r'(?:\s*,\s*' + _key + r')+\s*\]$',
  );
  static final _quoted = RegExp(_key);

  static _Projection? parse(String rule) {
    if (!rule.endsWith(']') || !rule.contains(',')) return null;
    final suffix = _suffix.firstMatch(rule);
    if (suffix == null) return null;
    final keys = <String>{};
    for (final m in _quoted.allMatches(suffix[0]!)) {
      final key = legadoStringLiteral(m[0]!);
      if (key == null) throw const LegadoJsonSyntax();
      keys.add(key);
    }
    final prefix = rule.substring(0, suffix.start);
    final recursive = prefix.endsWith('..');
    final base = recursive ? prefix.substring(0, prefix.length - 2) : prefix;
    final path = base.isEmpty ? r'$' : _normalize(base);
    return _Projection(prefix, JsonPath(path), keys, recursive);
  }

  Iterable<Object?> read(Object? data) sync* {
    final stack = [parent.readValues(data).iterator];
    while (stack.isNotEmpty) {
      final it = stack.last;
      if (!it.moveNext()) {
        stack.removeLast();
        continue;
      }
      final value = it.current;
      if (value is Map) {
        // Recursive descent selects only objects with every requested
        // property. A direct selection simply omits missing properties.
        if (!recursive ||
            (value.length >= keys.length && keys.every(value.containsKey))) {
          yield {
            for (final k in keys)
              if (value.containsKey(k)) k: value[k],
          };
        }
        if (recursive) stack.add(value.values.iterator);
      } else if (recursive && value is List) {
        stack.add(value.iterator);
      }
    }
  }
}

/// A directory can apply the same name and URL expressions thousands of times.
final class LegadoJsonPaths {
  final _compiled = <(bool, String), _Query>{};

  _Query _compile(String rule, {bool text = true, int depth = 0}) {
    if (depth > 16) throw const LegadoJsonSyntax();
    if (text && rule.contains('?')) {
      try {
        final raw = rule.replaceFirst(_prefix, '').trim();
        final filtered = _FilterStep.compile(raw, this, depth);
        if (filtered != null) return filtered;
      } on FormatException {
        // Keep the original JSONPath implementation for standard function
        // expressions such as length(@.title) and unsupported extensions.
      }
    }
    var normalized = _normalize(rule);
    final suffix = _method.firstMatch(normalized);
    if (suffix != null) normalized = normalized.substring(0, suffix.start);
    try {
      final raw = rule.replaceFirst(_prefix, '').trim();
      final projection = _Projection.parse(raw);
      return (
        projection: projection,
        filter: null,
        path: JsonPath(normalized),
        method: suffix?[1],
        // Inspect the source path, before rewriting a dot-number as a
        // key/index union. Quoted punctuation does not change cardinality.
        plural: _segments
            .allMatches(projection?.prefix ?? raw)
            .any((m) => m[1] != null),
      );
    } on FormatException {
      throw const LegadoJsonSyntax();
    }
  }

  _Query _query(String rule, {bool text = true}) {
    final key = (text, rule);
    final query = _compiled[key] ?? _compile(rule, text: text);
    if (rule.length <= 1024 && _compiled.length < 96) _compiled[key] = query;
    return query;
  }

  // Jayway read() preserves a selected array, even when it has a single
  // member. Wildcards, filters, unions and recursive paths also return lists.
  static final _segments = RegExp(
    r"""'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|(\.\.|[*?:,])""",
  );

  Object? readObject(String rule, Object? data, int limit) {
    final query = _query(rule);
    final matches = _matches(query, data, limit);
    final result = query.plural
        ? matches.take(limit + 1).toList()
        : matches.firstOrNull;
    if (result is List && result.length > limit) {
      throw const FormatException('Legado 脚本 JSON 列表过长');
    }
    return result;
  }

  // Jayway applies a terminal function to each JSONPath match. In
  // particular, a wildcard over volumes does not collapse the volumes
  // before computing each volume's chapter count.
  Iterable<Object?> _matches(
    _Query query,
    Object? data,
    int limit, {
    _FilterContext? context,
  }) {
    final values = query.projection?.read(data) ?? query.path.readValues(data);
    final filter = query.filter;
    if (filter != null) {
      return filter.read(values, context ?? _FilterContext(this, data, limit));
    }
    if (query.method == null) return values;
    return values.map(
      (value) => switch (query.method) {
        'keys' when value is Map => value.keys.take(limit + 1).toList(),
        'length' || 'size' => switch (value) {
          List v => v.length,
          Map v => v.length,
          _ => null,
        },
        'first' when value is List => value.firstOrNull,
        'last' when value is List => value.lastOrNull,
        _ => null,
      },
    );
  }

  /// AnalyzeByJSonPath.getList accepts a list, whereas getString and
  /// getStringList can also consume a single object or scalar. A wrapper
  /// object must not suppress the second branch of data||data.books.
  Iterable<Object?> readText(
    String rule,
    Object? data,
    int limit, {
    required bool rows,
  }) {
    final query = _query(rule);
    final matches = _matches(query, data, limit);
    // Indefinite selectors already produce the row sequence. Expanding
    // its members again would split [title, url] into two unrelated rows.
    if (query.plural) return matches.take(limit);
    final value = matches.firstOrNull;
    if (value is List) return value.take(limit);
    return rows || value == null ? const [] : [value];
  }

  // Other media types retain their existing flat URL list semantics.
  Iterable<Object?> read(String rule, Object? data, int limit) {
    final query = _query(rule, text: false);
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

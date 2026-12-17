part of 'legado_json.dart';

typedef _Test = bool Function(Object? row, _FilterContext context);
typedef _Operand = Object? Function(Object? row, _FilterContext context);

const _missing = Object();

/// Holds the original document, even when a previous predicate has selected
/// only a single volume. Cache $ paths per document, never across downloads.
final class _FilterContext {
  _FilterContext(this.paths, this.root, this.limit);
  final LegadoJsonPaths paths;
  final Object? root;
  final int limit;
  final _roots = <String, Object?>{};

  Object? read(_Query query, Object? row) {
    final values = paths._matches(query, row, limit, context: this);
    if (!query.plural) {
      final first = values.iterator;
      return first.moveNext() ? first.current : _missing;
    }
    final selected = values.take(limit + 1).toList();
    if (selected.length > limit) {
      throw const FormatException('Legado 过滤条件匹配项过多');
    }
    return selected;
  }
}

/// Jayway applies a predicate to an object itself, or to each array item.
/// A recursive filter tests each container in pre-order, including the root.
final class _FilterStep {
  _FilterStep(this.accept, this.recursive, this.tail, this.singleProperty);
  final bool singleProperty;
  static final _leaf = RegExp(
    r'^(?:\.[\w\u0080-\uffff-]+|\[' + _Projection._key + r'\])$',
  );
  final _Test accept;
  final bool recursive;
  final _Query? tail;

  static final _opening = RegExp(
    r"""'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|(\[\s*\?\s*\()""",
  );

  static _Query? compile(String path, LegadoJsonPaths paths, int depth) {
    for (final m in _opening.allMatches(path)) {
      if (m[1] == null) continue;
      var prefix = path.substring(0, m.start).trimRight();
      // Jayway prepends "$." to a rule without a root. A leading dot
      // in .[?(...)] consequently represents recursive descent.
      if (depth == 0 && prefix == '.') prefix = r'$..';
      final recursive = prefix.endsWith('..');
      if (recursive || prefix.endsWith('.')) {
        prefix = prefix.substring(0, prefix.length - (recursive ? 2 : 1));
      }
      final parser = _PredicateParser(path, m.end, paths, depth);
      final predicate = parser.expression();
      parser.require(')');
      parser.require(']');
      final rest = path.substring(parser.at).trim();
      final tail = rest.isEmpty ? null : paths._compile(rest, depth: depth + 1);
      return (
        path: JsonPath(prefix.isEmpty ? r'$' : _normalize(prefix)),
        projection: null,
        method: null,
        plural: true,
        filter: _FilterStep(predicate, recursive, tail, _leaf.hasMatch(rest)),
      );
    }
    return null;
  }

  Iterable<Object?> _select(
    Iterable<Object?> values,
    _FilterContext ctx,
  ) sync* {
    final stack = [values.iterator];
    while (stack.isNotEmpty) {
      final iter = stack.last;
      if (!iter.moveNext()) {
        stack.removeLast();
        continue;
      }
      final node = iter.current;
      if (node is Map) {
        if (accept(node, ctx)) yield node;
        if (recursive) stack.add(node.values.iterator);
      } else if (node is List) {
        if (!recursive || accept(node, ctx)) {
          // ScanPathToken attaches an array index to a following
          // property token. A leaf with no matching explicit index no
          // longer emits values for the remainder of this scan.
          if (recursive && singleProperty && node.isNotEmpty) return;
          for (final item in node) {
            if (recursive && tail != null || accept(item, ctx)) yield item;
          }
        }
        if (recursive) stack.add(node.iterator);
      }
    }
  }

  Iterable<Object?> read(Iterable<Object?> values, _FilterContext ctx) {
    final selected = _select(values, ctx);
    final next = tail;
    if (next == null) return selected;
    return selected.expand(
      (item) => ctx.paths._matches(next, item, ctx.limit, context: ctx),
    );
  }
}

// Compile the predicate once for an entire result set. A quoted "||" or an
// operator inside a filter belongs to the predicate, not to Legado's fallback.
final class _PredicateParser {
  _PredicateParser(this.text, this.at, this.paths, this.depth);
  final String text;
  int at;
  final LegadoJsonPaths paths;
  final int depth;
  static final _spaces = RegExp(r'\s+');
  static final _property = RegExp(r'^[@$]\.([\w\u0080-\uffff-]+)$');
  static final _step = RegExp(r'\.{1,2}(?:\*|[\w\u0080-\uffff-]+(?:\(\))?)');
  static final _quoted = _Projection._quoted;
  static final _literal = RegExp(
    r'true|false|null|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[Ee][+-]?\d+)?',
  );
  static final _op = RegExp(
    r'===|!==|==|!=|<=|>=|<|>|=~|(?:in|nin|contains|size|empty|subsetof|anyof|noneof|all)\b',
    caseSensitive: false,
  );

  String? _consume(RegExp pattern) {
    final m = pattern.matchAsPrefix(text, at);
    if (m == null) return null;
    at = m.end;
    return m[0];
  }

  bool _take(String token) {
    _consume(_spaces);
    if (!text.startsWith(token, at)) return false;
    at += token.length;
    return true;
  }

  void require(String token) {
    if (!_take(token)) throw const LegadoJsonSyntax();
  }

  _Test expression([int level = 0]) {
    final terms = [_and(level)];
    while (_take('||')) {
      terms.add(_and(level));
    }
    if (terms.length == 1) return terms.first;
    return (row, ctx) => terms.any((test) => test(row, ctx));
  }

  _Test _and(int level) {
    final terms = [_term(level)];
    while (_take('&&')) {
      terms.add(_term(level));
    }
    if (terms.length == 1) return terms.first;
    return (row, ctx) => terms.every((test) => test(row, ctx));
  }

  _Test _term(int level) {
    if (level > 32) throw const LegadoJsonSyntax();
    if (_take('!')) {
      final inner = _term(level + 1);
      return (row, ctx) => !inner(row, ctx);
    }
    if (_take('(')) {
      final inner = expression(level + 1);
      require(')');
      return inner;
    }
    final left = _operand();
    _consume(_spaces);
    final op = _consume(_op)?.toLowerCase();
    if (op == null) return (row, ctx) => !identical(left(row, ctx), _missing);
    final right = _operand();
    return (row, ctx) => _compare(left(row, ctx), op, right(row, ctx));
  }

  _Operand _operand() {
    _consume(_spaces);
    if (at >= text.length) throw const LegadoJsonSyntax();
    if (text[at] == '@' || text[at] == r'$') return _path();
    final pattern = _consume(legadoFilterPattern);
    if (pattern != null) {
      final end = pattern.lastIndexOf('/');
      final flags = pattern.substring(end + 1);
      final prefix = flags.isEmpty ? '' : '(?$flags)';
      final re = legadoRegex(prefix + pattern.substring(1, end), whole: true);
      return (_, _) => re;
    }
    final literal = _constant(0);
    return (_, _) => literal;
  }

  Object? _constant(int level) {
    if (level > 32) throw const LegadoJsonSyntax();
    if (_take('[')) {
      final items = <Object?>[];
      if (_take(']')) return items;
      do {
        items.add(_constant(level + 1));
      } while (_take(','));
      require(']');
      return items;
    }
    if (_take('{')) {
      final values = <String, Object?>{};
      if (_take('}')) return values;
      do {
        final key = _constant(level + 1);
        if (key is! String) throw const LegadoJsonSyntax();
        require(':');
        values[key] = _constant(level + 1);
      } while (_take(','));
      require('}');
      return values;
    }
    final token = _consume(_quoted);
    if (token != null) {
      final s = legadoStringLiteral(token);
      if (s == null) throw const LegadoJsonSyntax();
      return s;
    }
    final value = _consume(_literal);
    if (value == null) throw const LegadoJsonSyntax();
    return jsonDecode(value);
  }

  _Operand _path() {
    final start = at++;
    while (at < text.length) {
      if (_consume(_step) != null) continue;
      if (text[at] != '[') break;
      var brackets = 0;
      do {
        if (at >= text.length) throw const LegadoJsonSyntax();
        if (_consume(_quoted) != null ||
            _consume(legadoFilterPattern) != null) {
          continue;
        }
        final c = text[at++];
        if (c == '[') brackets++;
        if (c == ']') brackets--;
      } while (brackets > 0);
    }
    final raw = text.substring(start, at);
    final root = raw.startsWith(r'$');
    if (raw.length == 1) return (row, ctx) => root ? ctx.root : row;
    final key = _property.firstMatch(raw)?[1];
    if (key != null) {
      return (row, ctx) {
        final value = root ? ctx.root : row;
        return value is Map && value.containsKey(key) ? value[key] : _missing;
      };
    }
    final query = paths._compile(raw.substring(1), depth: depth + 1);
    if (!root) return (row, ctx) => ctx.read(query, row);
    return (_, ctx) =>
        ctx._roots.putIfAbsent(raw, () => ctx.read(query, ctx.root));
  }
}

final _decimal = RegExp(r'^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$');

bool _equals(Object? a, Object? b, {bool strict = false}) {
  if (identical(a, _missing) || identical(b, _missing)) return false;
  if (a == b) return true;
  // Jayway's StringNode compares rendered text, NumberNode parses the
  // right operand as a decimal. Equality is therefore directional.
  if (!strict && a is String && b is num) return a == b.toString();
  if (!strict && a is num && b is String) {
    return _decimal.hasMatch(b) && a == num.tryParse(b);
  }
  if (a is List && b is List && a.length == b.length) {
    for (var i = 0; i < a.length; i++) {
      if (!_equals(a[i], b[i], strict: true)) return false;
    }
    return true;
  }
  if (a is Map && b is Map && a.length == b.length) {
    return a.keys.every(
      (k) => b.containsKey(k) && _equals(a[k], b[k], strict: true),
    );
  }
  return false;
}

bool _compare(Object? a, String op, Object? b) {
  if (op == '==' || op == '===') return _equals(a, b, strict: op == '===');
  if (op == '!=' || op == '!==') return !_equals(a, b, strict: op == '!==');
  switch (op) {
    case '=~':
      if (a is RegExp) return _matchesPattern(a, b);
      return b is RegExp && _matchesPattern(b, a);
    case 'size':
    case 'empty':
      final length = switch (a) {
        String s => s.length,
        List list => list.length,
        _ => null,
      };
      if (length == null) return false;
      if (op == 'empty') return (length == 0) == b;
      return b is num && b.isFinite && length == b.toInt();
    case 'contains':
      if (a is String && b is String) return a.contains(b);
      return a is List && a.any((v) => _equals(b, v));
    case 'in':
    case 'nin':
      final found = b is List && b.any((v) => _equals(a, v));
      return op == 'in' ? found : !found;
    case 'subsetof':
    case 'anyof':
    case 'noneof':
      if (a is! List || b is! List) return false;
      bool included(Object? value) => b.any((v) => _equals(value, v));
      if (op == 'subsetof') return a.every(included);
      final common = a.any(included);
      return op == 'anyof' ? common : !common;
    case 'all':
      // Jayway 3.0.0 ALL accepts only programmatic ValueListNode operands.
      // Literal arrays and JSONPath references are JsonNodes and never match.
      return false;
  }
  final delta = switch ((a, b)) {
    (num x, num y) => x.compareTo(y),
    (String x, String y) => x.compareTo(y),
    _ => null,
  };
  if (delta == null) return false;
  return switch (op) {
    '<' => delta < 0,
    '<=' => delta <= 0,
    '>' => delta > 0,
    '>=' => delta >= 0,
    _ => false,
  };
}

bool _matchesPattern(RegExp pattern, Object? value) {
  bool matches(Object? item) {
    final input = item is String || item is num || item is bool ? '$item' : '';
    return pattern.matchAsPrefix(input) != null;
  }

  return value is List ? value.any(matches) : matches(value);
}

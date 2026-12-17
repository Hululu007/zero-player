import 'package:html/dom.dart' as dom;

import 'legado_rule_tokens.dart';

typedef _Test = bool Function(dom.Element);

final _extended = RegExp(
  r':(?:has|not|contains(?:Own)?|matches(?:Own)?|eq|lt|gt|nth-(?:last-)?(?:of-type|child))\(|:(?:first|last|only)-of-type\b|\[[\w-]+(?:~=|!=)',
  caseSensitive: false,
);

/// Standard CSS stays on the package:html path. For Jsoup extensions, filter
/// each compound in document order and join it to the preceding matches.
/// This keeps :not/:has and sibling filters from altering the source DOM.
Iterable<dom.Element> legadoCssQuery(dom.Node node, String rule) {
  if (!_extended.hasMatch(rule)) return _ordinary(node, rule);
  return _Query(node).run(rule, 0);
}

Iterable<dom.Element> _ordinary(dom.Node node, String css) sync* {
  // Jsoup includes the scope element for tag/class/id lookups. In particular
  // a bookList of anchors can use "a@href" to read the current row.
  if (node is dom.Element &&
      (css == node.localName ||
          css.startsWith('.') && node.classes.contains(css.substring(1)) ||
          css.startsWith('#') && node.id == css.substring(1))) {
    yield node;
  }
  yield* switch (node) {
    dom.Document doc => doc.querySelectorAll(css),
    dom.Element element => element.querySelectorAll(css),
    _ => const <dom.Element>[],
  };
}

final class _Query {
  _Query(this.scope);
  final dom.Node scope;
  var _remaining = 96;

  Iterable<dom.Element> run(String selector, int depth) {
    if (depth > 8 || --_remaining < 0) {
      throw const FormatException('Legado 选择器层数超过限制');
    }
    final parts = splitLegadoRule(selector, ',');
    if (parts.length == 1) return _group(parts.single, depth);
    if (parts.length > 32) throw const FormatException('Legado 选择器分组过多');
    final selected = <dom.Element>{
      for (final part in parts) ..._group(part, depth),
    };
    return _ordinary(scope, '*').where(selected.contains);
  }

  Iterable<dom.Element> _group(String group, int depth) {
    Set<dom.Element>? previous;
    for (final (join, part) in _steps(group)) {
      if (--_remaining < 0) throw const FormatException('Legado 选择器层数超过限制');
      final parent = previous;
      final tests = <_Test>[];
      if (parent != null) tests.add((e) => _related(e, join, parent));
      final base = StringBuffer();
      var start = 0;
      var at = 0;
      while (at < part.length) {
        if (part[at] == r'\') {
          at += 2;
          continue;
        }
        if (part[at] == '[') {
          final end = _end(part, at);
          final arg = part.substring(at + 1, end);
          final attribute = RegExp(r'^([\w-]+)(~=|!=)(.+)$').firstMatch(arg);
          if (attribute != null) {
            final name = attribute[1]!;
            final value = _unquote(attribute[3]!);
            if (attribute[2] == '~=') {
              final pattern = _pattern(value);
              tests.add(
                (e) =>
                    e.attributes.containsKey(name) &&
                    pattern.hasMatch(e.attributes[name]!),
              );
            } else {
              tests.add((e) => e.attributes[name] != value);
            }
            base.write(part.substring(start, at));
            start = end + 1;
          }
          at = end + 1;
          continue;
        }
        final token = part[at] == ':'
            ? _extended.matchAsPrefix(part, at)
            : null;
        if (token == null) {
          at++;
          continue;
        }
        base.write(part.substring(start, at));
        final callable = token[0]!.endsWith('(');
        final name = part
            .substring(at + 1, token.end - (callable ? 1 : 0))
            .toLowerCase();
        final end = callable ? _end(part, token.end - 1) : token.end - 1;
        final arg = callable ? part.substring(token.end, end).trim() : '';
        tests.add(_test(name, arg, depth));
        at = start = end + 1;
      }
      base.write(part.substring(start));
      final css = base.isEmpty ? '*' : base.toString();
      previous = _ordinary(
        scope,
        css,
      ).where((e) => tests.every((test) => test(e))).toSet();
      if (previous.isEmpty) break;
    }
    return previous ?? const [];
  }

  _Test _test(String name, String arg, int depth) {
    if (name == 'not') {
      final rejected = run(arg, depth + 1).toSet();
      return (element) => !rejected.contains(element);
    }
    if (name == 'has') {
      final direct = arg.startsWith('>');
      final parents = <dom.Element>{};
      for (final item in run(
        direct ? arg.substring(1).trim() : arg,
        depth + 1,
      )) {
        for (var p = item.parent; p != null; p = p.parent) {
          if (!parents.add(p) || direct || identical(p, scope)) break;
        }
      }
      return parents.contains;
    }
    if (name.startsWith('matches') || name.startsWith('contains')) {
      final own = name.endsWith('own');
      final regex = name.startsWith('matches') ? _pattern(arg) : null;
      final term = _unquote(arg).toLowerCase();
      return (e) {
        final value = own
            ? e.nodes.whereType<dom.Text>().map((n) => n.data).join(' ')
            : e.text;
        return regex?.hasMatch(value) ?? value.toLowerCase().contains(term);
      };
    }
    return _ordinal(name, arg);
  }
}

bool _related(dom.Element element, String join, Set<dom.Element> previous) {
  if (join == '>') return previous.contains(element.parent);
  if (join == '+') return previous.contains(element.previousElementSibling);
  if (join == '~') {
    for (
      var p = element.previousElementSibling;
      p != null;
      p = p.previousElementSibling
    ) {
      if (previous.contains(p)) return true;
    }
    return false;
  }
  for (var p = element.parent; p != null; p = p.parent) {
    if (previous.contains(p)) return true;
  }
  return false;
}

_Test _ordinal(String name, String arg) {
  final byTag = name.endsWith('of-type');
  final positions = <dom.Element, int>{};
  final counts = <(dom.Node, String?), int>{};
  final n = int.tryParse(arg);
  if (n == null && const {'eq', 'lt', 'gt'}.contains(name)) {
    throw const FormatException('Legado 位置选择器无效');
  }
  final formula = RegExp(
    r'^([+-]?\d*)n([+-]\d+)?$',
  ).firstMatch(arg.replaceAll(' ', ''));
  bool matches(int pos) {
    if (n != null) return pos == n;
    if (arg == 'odd') return pos.isOdd;
    if (arg == 'even') return pos.isEven;
    if (formula == null) throw const FormatException('Legado 位置选择器无效');
    final a = formula[1] == '-' ? -1 : int.tryParse(formula[1]!) ?? 1;
    final b = int.tryParse(formula[2] ?? '') ?? 0;
    return a == 0 ? pos == b : (pos - b) % a == 0 && (pos - b) ~/ a >= 0;
  }

  return (e) {
    final parent = e.parentNode;
    if (parent == null) return false;
    if (!positions.containsKey(e)) {
      for (final child in parent.children) {
        final key = (parent, byTag ? child.localName : null);
        positions[child] = counts[key] = (counts[key] ?? 0) + 1;
      }
    }
    final pos = positions[e]!;
    final count = counts[(parent, byTag ? e.localName : null)]!;
    return switch (name) {
      'eq' => pos - 1 == n,
      'lt' => pos - 1 < n!,
      'gt' => pos - 1 > n!,
      'first-of-type' => pos == 1,
      'last-of-type' => pos == count,
      'only-of-type' => count == 1,
      _ => matches(name.startsWith('nth-last-') ? count - pos + 1 : pos),
    };
  };
}

String _unquote(String s) =>
    s.length >= 2 && (s[0] == '"' || s[0] == "'") && s.endsWith(s[0])
    ? s.substring(1, s.length - 1)
    : s;

RegExp _pattern(String value) {
  final insensitive = value.startsWith('(?i)');
  return RegExp(
    insensitive ? value.substring(4) : value,
    caseSensitive: !insensitive,
  );
}

// Keep spaces, commas and combinators inside attributes and regexes intact.
Iterable<(String, String)> _steps(String text) sync* {
  var start = 0;
  var join = ' ';
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (c == r'\') {
      i++;
      continue;
    }
    if (c == '[' || c == '(') {
      i = _end(text, i);
      continue;
    }
    if (!'>+~'.contains(c) && c.trim().isNotEmpty) continue;
    if (i > start) {
      yield (join, text.substring(start, i));
      join = ' ';
    }
    if (c.trim().isNotEmpty) join = c;
    start = i + 1;
  }
  if (start < text.length) yield (join, text.substring(start));
}

int _end(String text, int start) {
  final expected = <String>[];
  String? quote;
  for (var i = start; i < text.length; i++) {
    final c = text[i];
    if (c == r'\') {
      i++;
      continue;
    }
    if (quote != null) {
      if (c == quote) quote = null;
    } else if (c == '"' || c == "'") {
      quote = c;
    } else if (c == '[') {
      expected.add(']');
    } else if (c == '(' && (expected.isEmpty || expected.last != ']')) {
      expected.add(')');
    } else if (expected.isNotEmpty && c == expected.last) {
      expected.removeLast();
      if (expected.isEmpty) return i;
    }
  }
  throw const FormatException('Legado 选择器括号未闭合');
}

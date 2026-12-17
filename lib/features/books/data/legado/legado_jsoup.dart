import 'package:html/dom.dart' as dom;

import 'legado_rule_tokens.dart';
import 'legado_jsoup_text.dart';

typedef _Test = bool Function(dom.Element);

final _extended = RegExp(
  r':(?:has|not|(?:contains|matches)(?:Whole(?:Own)?Text|Own)?|eq|lt|gt|nth-(?:last-)?(?:of-type|child))\(|:(?:first|last|only)-(?:of-type|child)\b|:(?:first|last)(?![\w-])|\[',
  caseSensitive: false,
);

/// Standard CSS stays on the package:html path. For Jsoup extensions, filter
/// each compound in document order and join it to the preceding matches.
/// This keeps :not/:has and sibling filters from altering the source DOM.
Iterable<dom.Element> legadoCssQuery(dom.Node node, String rule) {
  // A field can repeat the list selector on the current row. Element
  // queries in package:html skip that row and can see its outside ancestors.
  if (!_extended.hasMatch(rule) &&
      !(node is dom.Element && rule.contains(',')) &&
      !rule.trimLeft().startsWith('>')) {
    return _ordinary(node, rule);
  }
  return _Query(node).run(rule, 0);
}

final _simple = RegExp(r'^([a-zA-Z][\w-]*|\*)?((?:[.#][\w\u0080-\uffff-]+)*)$');
final _parts = RegExp(r'([.#])([\w\u0080-\uffff-]+)');

bool _includesSelf(dom.Element e, String css) {
  final match = _simple.firstMatch(css);
  if (match == null || css.isEmpty) return false;
  final tag = match[1]?.toLowerCase();
  if (tag != null && tag != '*' && tag != e.localName) return false;
  return _parts
      .allMatches(match[2]!)
      .every((m) => m[1] == '#' ? e.id == m[2] : e.classes.contains(m[2]));
}

// Jsoup accepts bare attribute values containing colons, slashes and spaces.
// Compare on the parsed element itself so values are never reinterpreted as CSS.
final _presence = RegExp(r'^\s*@?(\^?)([\w:.\u0080-\uffff-]+)\s*$');
final _attribute = RegExp(
  r'^\s*@?([\w-]+)\s*([~!^$*]?=)\s*(.+?)\s*$',
  dotAll: true,
);
_Test _attributeTest(RegExpMatch match) {
  final name = match[1]!.toLowerCase();
  final op = match[2]!;
  final raw = _unquote(match[3]!);
  if (op == '~=') {
    final pattern = _pattern(raw);
    return (e) =>
        e.attributes.containsKey(name) && pattern.hasMatch(e.attributes[name]!);
  }
  final value = raw.toLowerCase();
  return (e) {
    final attr = e.attributes[name]?.toLowerCase();
    if (op == '!=') return attr != value;
    if (attr == null) return false;
    return switch (op) {
      '^=' => attr.startsWith(value),
      r'$=' => attr.endsWith(value),
      '*=' => attr.contains(value),
      _ => attr.trim() == value,
    };
  };
}

Iterable<dom.Element> _ordinary(dom.Node node, String css) sync* {
  // Jsoup includes the scope element for tag/class/id lookups. In particular
  // a bookList of anchors can use "a@href" to read the current row.
  if (node is dom.Element && _includesSelf(node, css)) yield node;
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

  // Compound selectors often test the same tag in many comma-separated
  // alternatives. Reuse one traversal for each simple tag within this
  // query only. The next query sees all edits made to the DOM.
  final _tags = <String, List<dom.Element>>{};
  static final _tag = RegExp(r'^(?:\*|[a-zA-Z][\w-]*)$');
  Iterable<dom.Element> _candidates(String css) {
    if (!_tag.hasMatch(css)) return _ordinary(scope, css);
    return _tags.putIfAbsent(css, () => _ordinary(scope, css).toList());
  }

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
    return _candidates('*').where(selected.contains);
  }

  Iterable<dom.Element> _group(
    String group,
    int depth, {
    bool relative = false,
  }) {
    Set<dom.Element>? previous;
    final path = <(String, Set<dom.Element>)>[];
    for (final (join, part) in _steps(group)) {
      if (--_remaining < 0) throw const FormatException('Legado 选择器层数超过限制');
      final parent = previous;
      final tests = <_Test>[];
      String? edge;
      if (parent != null) {
        tests.add((e) => _related(e, join, parent));
      } else if (!relative && join == '>') {
        tests.add((e) => identical(e.parentNode, scope));
      }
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
          final attribute = _attribute.firstMatch(arg);
          final present = _presence.firstMatch(arg);
          if (attribute != null || present != null) {
            if (attribute != null) {
              tests.add(_attributeTest(attribute));
            } else {
              final name = present![2]!.toLowerCase();
              tests.add(
                present[1]!.isEmpty
                    ? (e) => e.attributes.containsKey(name)
                    : (e) => e.attributes.keys.any(
                        (k) => k.toString().startsWith(name),
                      ),
              );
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
        if (name == 'first' || name == 'last') {
          edge = name;
        } else {
          tests.add(_test(name, arg, depth));
        }
        at = start = end + 1;
      }
      base.write(part.substring(start));
      final css = base.isEmpty ? '*' : base.toString();
      previous = _candidates(
        css,
      ).where((e) => tests.every((test) => test(e))).toSet();
      if (previous.isEmpty) break;
      if (edge != null) {
        previous = {edge == 'first' ? previous.first : previous.last};
      }
      if (relative) path.add((join, previous));
    }
    if (!relative || previous == null || previous.isEmpty) {
      return previous ?? const [];
    }
    // For :has(> ol > li a), the subject is the parent of ol, not of a.
    // Work back through matching steps once, sharing ancestors across rows.
    var current = previous;
    for (var i = path.length - 1; i >= 0; i--) {
      final (join, _) = path[i];
      final parents = <dom.Element>{};
      for (final node in current) {
        if (identical(node, scope)) continue;
        if (join == '+' || join == '~') {
          for (
            var p = node.previousElementSibling;
            p != null;
            p = p.previousElementSibling
          ) {
            if (!parents.add(p) || join == '+') break;
          }
        } else {
          for (var p = node.parent; p != null; p = p.parent) {
            if (!parents.add(p) || join == '>' || identical(p, scope)) break;
          }
        }
      }
      if (i > 0) parents.retainAll(path[i - 1].$2);
      current = parents;
      if (current.isEmpty) break;
    }
    return current;
  }

  _Test _test(String name, String arg, int depth) {
    if (name == 'not') {
      final rejected = run(arg, depth + 1).toSet();
      return (element) => !rejected.contains(element);
    }
    if (name == 'has') {
      final groups = splitLegadoRule(arg, ',');
      if (depth >= 8 || groups.length > 32 || --_remaining < 0) {
        throw const FormatException('Legado 选择器层数或分组超过限制');
      }
      final parents = <dom.Element>{
        for (final group in groups) ..._group(group, depth + 1, relative: true),
      };
      return parents.contains;
    }
    if (name.startsWith('matches') || name.startsWith('contains')) {
      final own = name.contains('own');
      final whole = name.contains('whole');
      final regex = name.startsWith('matches') ? _pattern(arg) : null;
      final term = _unquote(arg);
      return (e) {
        final value = legadoElementText(e, own: own, whole: whole);
        return regex?.hasMatch(value) ??
            (whole
                ? value.contains(term)
                : value.toLowerCase().contains(term.toLowerCase()));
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
      'first-of-type' || 'first-child' => pos == 1,
      'last-of-type' || 'last-child' => pos == count,
      'only-of-type' || 'only-child' => count == 1,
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

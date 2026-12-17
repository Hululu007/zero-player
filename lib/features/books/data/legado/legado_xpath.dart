import 'package:html/dom.dart' as dom;
import 'package:xpath_selector_html_parser/xpath_selector_html_parser.dart';

import 'legado_rule_tokens.dart';

// XPath predicates in the book catalog are local to each group of siblings.
// Keep the original nodes for the next rule, including the root of a search row.
Iterable<Object?> selectLegadoXPath(dom.Node node, String rule) {
  final path = rule.trim();
  try {
    return _Path().read(node, path);
  } on _OtherSyntax {
    // Preserve expressions supported by the general XPath adapter.
    final root = node is dom.Document ? node.documentElement : node;
    if (root == null) return const [];
    final result = HtmlXPath.node(
      root,
    ).query(path.startsWith('.//') ? path.substring(1) : path);
    if (result.attrs.any((attribute) => attribute != null)) return result.attrs;
    return result.nodes.map((node) => node.node);
  }
}

final class _OtherSyntax implements Exception {
  const _OtherSyntax();
}

typedef _Predicate = bool Function(dom.Node node, int index, int length);

final _step = RegExp(
  r'^((?:(?:following-sibling|preceding-sibling|child|parent|self)::)?(?:text\(\)|[\w-]+|\*))',
);
final _attribute = RegExp(r'^@\s*([\w:-]+)$');
final _fields = RegExp(r'@(html|all|text|ownText)$');
final _index = RegExp(r'^(?:last(?:\(\))?(?:\s*-\s*(\d+))?|(-?\d+))$');
final _position = RegExp(r'^position\(\)\s*(>=|<=|!=|=|>|<)\s*(\d+|last\(\))$');
final _compare = RegExp(
  r'''^(?:(contains|starts-with)\(\s*)?(@[\w:-]+|class|text\(\)|\.)\s*(!=|=|,)\s*(["'])(.*?)\4\s*(\)?)$''',
  dotAll: true,
);

_Predicate _test(String expression, int depth) {
  if (depth > 8) throw const FormatException('XPath 条件嵌套过深');
  for (final op in [' or ', ' and ']) {
    final parts = splitLegadoRule(expression, op);
    if (parts.length <= 1) continue;
    if (parts.length > 32) throw const FormatException('XPath 条件过多');
    final predicates = parts.map((p) => _test(p, depth + 1)).toList();
    return op == ' or '
        ? (n, i, l) => predicates.any((test) => test(n, i, l))
        : (n, i, l) => predicates.every((test) => test(n, i, l));
  }
  if (expression.startsWith('not(') && expression.endsWith(')')) {
    final sub = _test(
      expression.substring(4, expression.length - 1).trim(),
      depth + 1,
    );
    return (n, i, l) => !sub(n, i, l);
  }
  final position = _position.firstMatch(expression);
  if (position != null) {
    final target = int.tryParse(position[2]!);
    return (n, i, l) {
      final rhs = target ?? l;
      return switch (position[1]) {
        '>' => i > rhs,
        '>=' => i >= rhs,
        '<' => i < rhs,
        '<=' => i <= rhs,
        '!=' => i != rhs,
        _ => i == rhs,
      };
    };
  }
  final index = _index.firstMatch(expression);
  if (index != null) {
    final number = int.tryParse(index[2] ?? '');
    final offset = int.tryParse(index[1] ?? '0') ?? 0;
    return (n, i, l) =>
        i ==
        (number == null
            ? l - offset
            : number < 0
            ? l + 1 + number
            : number);
  }
  final compare = _compare.firstMatch(expression);
  if (compare != null &&
      (compare[1] != null) == (compare[3] == ',' && compare[6] == ')')) {
    final key = compare[2]!;
    final expected = compare[5]!;
    bool check(String? value) =>
        value != null &&
        switch (compare[1]) {
          'contains' => value.contains(expected),
          'starts-with' => value.startsWith(expected),
          _ => compare[3] == '!=' ? value != expected : value == expected,
        };
    return (n, i, l) {
      if (key == 'text()') {
        return n.nodes.whereType<dom.Text>().any((t) => check(t.data.trim()));
      }
      if (key == '.') return check(n.text);
      return check(n.attributes[key.startsWith('@') ? key.substring(1) : key]);
    };
  }
  final attr = _attribute.firstMatch(expression)?[1];
  if (attr != null) return (n, i, l) => n.attributes.containsKey(attr);
  if (RegExp(r'^[a-zA-Z][\w-]*$').hasMatch(expression)) {
    return (n, i, l) =>
        n.children.any((child) => child.localName == expression);
  }
  throw const _OtherSyntax();
}

final class _Axis {
  _Axis(this.direction, this.tag, this.tests);
  final String direction, tag;
  final List<_Predicate> tests;
  factory _Axis.parse(String step) {
    if (step == '..' || step == '.') {
      return _Axis(step == '..' ? 'parent' : 'self', '*', []);
    }
    final match = _step.firstMatch(step);
    if (match == null) throw const _OtherSyntax();
    final segments = match[1]!.split('::');
    final tests = <_Predicate>[];
    var start = match.end;
    while (start < step.length) {
      if (step[start] != '[') throw const _OtherSyntax();
      String? quote;
      var end = start + 1;
      for (; end < step.length; end++) {
        final c = step[end];
        if (quote != null) {
          if (c == quote) quote = null;
        } else if (c == '"' || c == "'") {
          quote = c;
        } else if (c == ']') {
          break;
        } else if (c == '[') {
          throw const _OtherSyntax();
        }
      }
      if (end == step.length) throw const _OtherSyntax();
      if (tests.length >= 16) throw const FormatException('XPath 条件过多');
      tests.add(_test(step.substring(start + 1, end).trim(), 0));
      start = end + 1;
    }
    return _Axis(
      segments.length == 1 ? 'child' : segments.first,
      segments.last,
      tests,
    );
  }

  Iterable<dom.Node> candidates(dom.Node n) sync* {
    switch (direction) {
      case 'parent':
        if (n.parentNode case final parent?) yield parent;
      case 'self':
        yield n;
      case 'following-sibling':
      case 'preceding-sibling':
        final parent = n.parentNode;
        if (parent == null) return;
        final siblings = parent.nodes;
        final step = direction == 'following-sibling' ? 1 : -1;
        for (
          var i = siblings.indexOf(n) + step;
          i >= 0 && i < siblings.length;
          i += step
        ) {
          yield siblings[i];
        }
      default:
        yield* n.nodes;
    }
  }

  bool matches(dom.Node n) => tag == 'text()'
      ? n is dom.Text
      : n is dom.Element && (tag == '*' || n.localName == tag);
}

final class _Path {
  var _remaining = 1500000;
  void _charge(int n) {
    if ((_remaining -= n) < 0) throw const FormatException('XPath 节点超过限制');
  }

  // Depth-first order includes interleaved text before and after inline tags.
  Iterable<dom.Node> _tree(dom.Node root) sync* {
    final stack = <dom.Node>[root];
    while (stack.isNotEmpty) {
      final current = stack.removeLast();
      yield current;
      _charge(current.nodes.length);
      stack.addAll(current.nodes.reversed);
    }
  }

  Iterable<dom.Node> _filter(_Axis axis, Iterable<dom.Node> input) {
    var group = input.where((n) {
      _charge(1);
      return axis.matches(n);
    }).toList();
    for (final test in axis.tests) {
      _charge(group.length);
      group = [
        for (final (i, n) in group.indexed)
          if (test(n, i + 1, group.length)) n,
      ];
    }
    return group;
  }

  Iterable<Object?> read(dom.Node root, String rule) {
    if (rule.length > 16384) throw const FormatException('XPath 规则过长');
    final suffix = _fields.firstMatch(rule);
    if (suffix != null && suffix.start > 0 && rule[suffix.start - 1] != '/') {
      rule = '${rule.substring(0, suffix.start)}/${suffix[1]}()';
    }
    final steps = splitLegadoRule(rule, '/');
    if (steps.length > 80) throw const FormatException('XPath 路径过长');
    var deep = false;
    var nodes = <dom.Node>{root};
    for (var i = 0; i < steps.length; i++) {
      final part = steps[i];
      if (part.isEmpty) {
        deep = i > 0;
        continue;
      }
      if (i == steps.length - 1) {
        final attr = _attribute.firstMatch(part)?[1];
        if (attr != null) {
          final targets = deep ? nodes.expand(_tree) : nodes;
          return targets
              .whereType<dom.Element>()
              .map((n) => n.attributes[attr])
              .whereType<String>();
        }
        if (const {'html()', 'all()', 'ownText()'}.contains(part)) {
          return nodes.whereType<dom.Element>().map(
            (e) => part == 'ownText()'
                ? e.nodes.whereType<dom.Text>().map((t) => t.data).join(' ')
                : e.outerHtml,
          );
        }
      }
      final axis = _Axis.parse(part);
      final next = <dom.Node>{};
      for (final node in nodes) {
        if (!deep) {
          next.addAll(_filter(axis, axis.candidates(node)));
          continue;
        }
        // A // step applies its position test per parent, then emits the
        // nodes in document order. Never flatten text of each ancestor.
        if (axis.tests.isEmpty && axis.direction == 'child') {
          next.addAll(
            _tree(
              node,
            ).where((e) => (!identical(e, node) || i == 2) && axis.matches(e)),
          );
        } else {
          final selected = <dom.Node>{};
          for (final parent in _tree(node).where((n) => n is! dom.Text)) {
            selected.addAll(_filter(axis, axis.candidates(parent)));
          }
          next.addAll(_tree(node).where(selected.contains));
        }
      }
      deep = false;
      nodes = next;
      if (nodes.isEmpty) return const [];
    }
    return nodes.map((n) => n is dom.Text ? n.data : n);
  }
}

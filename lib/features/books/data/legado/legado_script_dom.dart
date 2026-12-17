import 'package:html/dom.dart' as dom;

import '../book_html.dart';
import 'legado_script_budget.dart';

/// Per-evaluation references preserve parent/sibling relationships and avoid
/// reparsing every element of a result list. No Dart object is exposed to JS.
final class LegadoScriptDom {
  LegadoScriptDom(this.budget);

  final LegadoScriptBudget budget;
  static const _key = '__zpElementId';
  final _nodes = <dom.Node>[];
  final _ids = Map<dom.Node, int>.identity();
  final _copies = Set<dom.Document>.identity();

  Object? encode(Object? value) {
    if (value is dom.Node) {
      final id = _ids.putIfAbsent(value, () {
        if (_nodes.length >= LegadoScriptBudget.maxNodes) {
          throw const FormatException('Legado 脚本节点过多');
        }
        _nodes.add(value);
        return _nodes.length - 1;
      });
      return {_key: id};
    }
    if (value is List) {
      if (value.length > LegadoScriptBudget.maxNodes) {
        throw const FormatException('Legado 脚本节点过多');
      }
      // Nested JSON arrays need no node wrapping.
      return [for (final item in value) item is dom.Node ? encode(item) : item];
    }
    if (value is RegExpMatch) {
      return [for (var i = 0; i <= value.groupCount; i++) value[i]];
    }
    return value;
  }

  Object? decode(Object? value) {
    if (value is List) return value.map(_node).toList();
    return _node(value);
  }

  Object? _node(Object? value) {
    if (value is! Map || value.length != 1 || !value.containsKey(_key)) {
      return value;
    }
    final id = value[_key];
    if (id is! int || id < 0 || id >= _nodes.length) {
      throw const FormatException('Legado 脚本节点已失效');
    }
    return _nodes[id];
  }

  Object? parse(String html) {
    final copy = parseBookHtml(html, keepNavigation: true);
    budget.checkNode(copy);
    _copies.add(copy);
    return encode(copy);
  }

  Object? read(String rule, Object? target) {
    if (target is! dom.Node) return '';
    if (rule == 'parent') return encode(target.parent);
    if (rule == 'children') return encode(target.children);
    if (target is dom.Element) {
      if (rule == 'next') return encode(target.nextElementSibling);
      if (rule == 'prev') return encode(target.previousElementSibling);
      if (rule == 'tag') return target.localName;
      if (rule.startsWith('has:')) {
        return target.attributes.containsKey(rule.substring(4));
      }
      if (rule.startsWith('attr:')) {
        return target.attributes[rule.substring(5)] ?? '';
      }
      if (rule.startsWith('is:')) {
        final parent = target.parentNode;
        return parent != null &&
            bookElements(
              parent,
              rule.substring(3),
              limit: null,
            ).contains(target);
      }
      if (rule == 'remove') {
        dom.Node root = target;
        while (root.parentNode != null) {
          root = root.parentNode!;
        }
        if (!_copies.contains(root)) {
          throw const FormatException('请在 Jsoup.parse 的页面副本上清理节点');
        }
        target.remove();
        return null;
      }
    }
    budget.checkNode(target);
    return switch (rule) {
      'text' => (target.text ?? '').trim(),
      'ownText' => plainBookText(target, own: true),
      'html' when target is dom.Element => target.innerHtml,
      'outerHtml' when target is dom.Element => target.outerHtml,
      'html' || 'outerHtml' when target is dom.Document => target.outerHtml,
      _ => '',
    };
  }
}

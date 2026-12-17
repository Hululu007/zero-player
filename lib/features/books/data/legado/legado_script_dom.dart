import 'package:html/dom.dart' as dom;

import '../book_html.dart';
import 'legado_jsoup.dart';
import 'legado_jsoup_markup.dart';
import 'legado_jsoup_text.dart';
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
      return [
        for (final item in value)
          item is dom.Node || item is RegExpMatch ? encode(item) : item,
      ];
    }
    if (value is RegExpMatch) {
      return [for (var i = 0; i <= value.groupCount; i++) value[i] ?? ''];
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

  // Jsoup.select accepts CSS directly. In particular, :matches and [n]
  // are not Legado regex modes or position suffixes here.
  Object? select(String css, Object? target, int limit) {
    if (target is! dom.Node || css.trim().isEmpty) return const [];
    if (css.length > 4096 || css.contains('\x00')) {
      throw const FormatException('Jsoup 选择器过长或无效');
    }
    final matches = legadoCssQuery(target, css.trim()).take(limit + 1).toList();
    if (matches.length > limit) throw const FormatException('Jsoup 选择结果超过限制');
    return encode(matches);
  }

  void _editable(dom.Node node) {
    dom.Node root = node;
    while (root.parentNode != null) {
      root = root.parentNode!;
    }
    if (!_copies.contains(root)) {
      throw const FormatException('请在 Jsoup.parse 的页面副本上清理节点');
    }
  }

  Object? update(String method, Object? args) {
    if (args case [final Map ref, final String text]) {
      final node = _node(ref);
      if (node is! dom.Element) throw const FormatException('Jsoup 节点无效');
      _editable(node);
      if (method == 'text') {
        node.text = text;
      } else if (method == 'html') {
        // As with Jsoup.parse, the edited copy never runs scripts or loads
        // resources. Only retain nodes allowed by the book HTML parser.
        final fragment = parseBookHtml(text, keepNavigation: true);
        budget.checkNode(fragment);
        node.nodes.clear();
        node.nodes.addAll(fragment.body?.nodes.toList() ?? const <dom.Node>[]);
      } else {
        throw const FormatException('Jsoup 操作无效');
      }
      budget.checkNode(node);
      return null;
    }
    throw const FormatException('Jsoup 参数无效');
  }

  Object? read(String rule, Object? target) {
    if (target is! dom.Node) return '';
    if (rule == 'parent') return encode(target.parent);
    if (rule == 'parents') {
      return encode([for (var p = target.parent; p != null; p = p.parent) p]);
    }
    if (target is dom.Document) {
      if (rule == 'body') return encode(target.body);
      if (rule == 'head') return encode(target.head);
      if (rule == 'title') {
        final title = target.querySelector('title');
        return title == null ? '' : legadoElementText(title);
      }
    }
    if (rule == 'children') return encode(target.children);
    if (rule == 'textNodes') {
      return encode(
        target.nodes
            .whereType<dom.Text>()
            .take(LegadoScriptBudget.maxNodes + 1)
            .toList(),
      );
    }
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
            legadoCssQuery(parent, rule.substring(3)).contains(target);
      }
      if (rule == 'remove') {
        if (target.parentNode == null) return null;
        _editable(target);
        target.remove();
        return null;
      }
    }
    budget.checkNode(target);
    return switch (rule) {
      'text' => legadoElementText(target),
      'ownText' => legadoElementText(target, own: true),
      'wholeText' => legadoElementText(target, whole: true),
      'wholeOwnText' => legadoElementText(target, whole: true, own: true),
      'outerHtml' when target is dom.Text => target.data,
      'html' when target is dom.Element => legadoInnerHtml(target),
      'html' || 'outerHtml'
          when target is dom.Element || target is dom.Document =>
        legadoOuterHtml([target], includeData: true),
      _ => '',
    };
  }
}

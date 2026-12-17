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

  int _id(dom.Node node) => _ids.putIfAbsent(node, () {
    if (_nodes.length >= LegadoScriptBudget.maxNodes) {
      throw const FormatException('Legado 脚本节点过多');
    }
    _nodes.add(node);
    return _nodes.length - 1;
  });

  Object? encode(Object? value) {
    if (value is dom.Node) return {_key: _id(value)};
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

  // Jsoup.parse(src) may edit its own copy, never the page from which it
  // was selected. Check the original tree before recursively cloning it.
  Object? copy(dom.Document source) {
    budget.checkNode(source);
    final clone = source.clone(true);
    _copies.add(clone);
    return encode(clone);
  }

  Object? parse(String html) {
    final copy = parseBookHtml(html, keepNavigation: true);
    budget.checkNode(copy);
    _copies.add(copy);
    return encode(copy);
  }

  // Jsoup.select accepts CSS directly. In particular, :matches and [n]
  // are not Legado regex modes or position suffixes here.
  Object? select(
    String css,
    Object? target,
    int limit, {
    bool idsOnly = false,
  }) {
    if (target is! dom.Node || css.trim().isEmpty) return const [];
    if (css.length > 4096 || css.contains('\x00')) {
      throw const FormatException('Jsoup 选择器过长或无效');
    }
    final matches = legadoCssQuery(target, css.trim()).take(limit + 1).toList();
    if (matches.length > limit) throw const FormatException('Jsoup 选择结果超过限制');
    // select() always returns nodes. Use a flat ID list for this private
    // channel so a long chapter list does not cross as thousands of maps.
    return idsOnly ? matches.map(_id).toList() : encode(matches);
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

  // Resolve ordered handles in one native call. Only expose the same
  // read-only fields as the individual methods. The caller also charges the
  // exact JSON size before returning the result to QuickJS.
  Object group(String rule, Object? input) {
    final attr = rule.startsWith('attr:') ? rule.substring(5) : null;
    final each = rule == 'eachText';
    if (input is! List ||
        input.length > LegadoScriptBudget.maxNodes ||
        (attr == null &&
            !each &&
            !const {'outerHtml', 'html', 'text'}.contains(rule))) {
      throw const FormatException('Jsoup 节点组无效');
    }
    final fields = <String>[];
    var remaining = LegadoScriptBudget.maxBytes;
    for (final id in input) {
      if (id is! int || id < 0 || id >= _nodes.length) {
        throw const FormatException('Jsoup 节点无效');
      }
      final item = _nodes[id];
      if (attr != null &&
          (item is! dom.Element || !item.attributes.containsKey(attr))) {
        continue;
      }
      final field = read(each ? 'text' : rule, item) as String;
      remaining -= field.length + 1;
      if (remaining < 0) throw const FormatException('Legado 脚本辅助数据超过限制');
      fields.add(field);
    }
    return each || attr != null
        ? fields
        : fields.join(rule == 'text' ? ' ' : '\n');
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

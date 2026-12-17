import 'dart:convert';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import 'legado_script.dart';
import 'legado_script_budget.dart';

/// Handles only a disposable HTML tree. No app state, credentials or platform
/// objects are exposed to scripts. Handles are valid for this render only.
final class LegadoPageDom {
  LegadoPageDom(this.base, this.document, this.resources) {
    budget.checkNode(document);
    handle(document);
  }

  static const maxResources = 4;
  final Uri base;
  final dom.Document document;
  final Map<String, String> resources;
  final budget = LegadoScriptBudget();
  final _nodes = <dom.Node>[];
  final _handles = Map<dom.Node, int>.identity();
  Object? failure;
  int _calls = 0;
  bool changed = false;

  int handle(dom.Node node) => _handles.putIfAbsent(node, () {
    if (_nodes.length >= 16384) throw const FormatException('动态页面节点过多');
    _nodes.add(node);
    return _nodes.length - 1;
  });

  int? _ref(dom.Node? node) => node == null ? null : handle(node);

  dom.Node _node(Object? index) {
    if (index is! int || index < 0 || index >= _nodes.length) {
      throw const FormatException('动态页面节点无效');
    }
    return _nodes[index];
  }

  String call(Object? input) {
    if (failure != null) return '';
    try {
      if (++_calls > 4096 ||
          input is! List ||
          input.length != 4 ||
          input.first is! String ||
          budget.chargeJson(input) > 2 * 1024 * 1024) {
        throw const FormatException('动态页面操作超过限制');
      }
      final result = _dispatch(
        input.first,
        _node(input[1]),
        input[2],
        input[3],
      );
      budget.chargeJson(result);
      return jsonEncode(result);
    } on Object catch (error) {
      // Never unwind through the native callback. Even a page that swallows
      // the JS exception cannot make a pending document or budget error vanish.
      failure = error;
      return '';
    }
  }

  String? resource(String address) {
    if (address.length > 4096 || address.isEmpty || address.startsWith('#')) {
      return null;
    }
    final Uri uri;
    try {
      uri = base.resolve(address).removeFragment();
    } on FormatException {
      return null;
    }
    Uri canonical(Uri address) => address.path.isEmpty
        ? address.replace(path: '/').removeFragment()
        : address.removeFragment();
    if (uri.scheme != 'https' ||
        !uri.hasAuthority ||
        uri.userInfo.isNotEmpty ||
        uri.origin != base.origin ||
        canonical(uri) == canonical(base)) {
      return null;
    }
    final key = uri.toString();
    // Ignore further optional scripts once the per-page limit is reached.
    if (resources.containsKey(key)) return resources[key];
    if (resources.length >= maxResources) return null;
    throw LegadoNeedsDocument(key);
  }

  Object? _dispatch(String action, dom.Node node, Object? arg, Object? value) {
    final el = node is dom.Element ? node : null;
    final key = arg is String ? arg : '';
    switch (action) {
      case 'load':
        return resource(key);
      case 'resolve':
        try {
          return base.resolve(key).toString();
        } on FormatException {
          return key;
        }
      case 'find':
        if (key.isEmpty || key.length > 512) return const <int>[];
        try {
          final items = node is dom.Document
              ? node.querySelectorAll(key)
              : el?.querySelectorAll(key);
          return items?.take(4096).map(handle).toList() ?? <int>[];
        } on FormatException {
          return const <int>[];
        }
      case 'id':
        if (key.length > 512) return null;
        return _ref(
          document
              .querySelectorAll('[id]')
              .where((e) => e.id == key)
              .firstOrNull,
        );
      case 'tag':
        return el?.localName?.toUpperCase();
      case 'type':
        return node.nodeType;
      case 'get':
        return el?.attributes[key];
      case 'parent':
        return _ref(node.parentNode);
      case 'children':
        return [
          for (final n in node.nodes)
            if (arg == true || n is dom.Element) handle(n),
        ];
      case 'next':
        return _ref(el?.nextElementSibling);
      case 'previous':
        return _ref(el?.previousElementSibling);
      case 'text':
        budget.checkNode(node);
        return node.text ?? '';
      case 'inner':
        budget.checkNode(node);
        return el?.innerHtml ?? '';
      case 'outer':
        budget.checkNode(node);
        return el?.outerHtml ?? '';
      case 'element':
        if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9:_-]{0,60}$').hasMatch(key)) {
          return null;
        }
        return handle(dom.Element.tag(key));
      case 'textNode':
        return handle(dom.Text(key));
      case 'set':
        if (!RegExp(r'^[a-zA-Z_:][a-zA-Z0-9_.:-]{0,126}$').hasMatch(key)) {
          return false;
        }
        if (value == null) {
          el?.attributes.remove(key);
        } else if (value is String) {
          el?.attributes[key] = value;
        }
      case 'putText':
        node.text = key;
      case 'putHtml':
        el?.innerHtml = key;
      case 'remove':
        if (node != document) node.remove();
      case 'insert':
        final child = _node(arg);
        if (el == null || child == document) return false;
        final before = value == null ? null : _node(value);
        if (before != null && before.parentNode != el) return false;
        _insert(el, child, before);
      case 'write':
        final target = el?.parentNode;
        final parent = target is dom.Element && target.localName != 'head'
            ? target
            : document.body;
        if (parent == null) return false;
        final fragment = html.parseFragment(
          key,
          container: parent.localName ?? 'div',
        );
        budget.checkNode(fragment);
        for (final item in fragment.nodes.toList()) {
          _insert(parent, item, parent == target ? el : null);
        }
      case 'adjacent':
        if (el == null || value is! String) return false;
        final outside = key == 'beforebegin' || key == 'afterend';
        final parent = outside ? el.parentNode : el;
        if (parent is! dom.Element) return false;
        final before = switch (key) {
          'beforebegin' => el,
          'afterbegin' => el.nodes.firstOrNull,
          'afterend' => el.nextElementSibling,
          _ => null,
        };
        final fragment = html.parseFragment(
          value,
          container: parent.localName ?? 'div',
        );
        budget.checkNode(fragment);
        for (final item in fragment.nodes.toList()) {
          _insert(parent, item, before);
        }
      default:
        throw const FormatException('不支持该动态页面操作');
    }
    changed = true;
    return true;
  }

  void _insert(dom.Element parent, dom.Node child, dom.Node? before) {
    var depth = 0;
    for (
      dom.Node? cursor = parent;
      cursor != null;
      cursor = cursor.parentNode
    ) {
      if (cursor == child || ++depth > LegadoScriptBudget.maxDepth) {
        throw const FormatException('动态页面节点层级无效');
      }
    }
    if (child == before) return;
    child.remove();
    parent.insertBefore(child, before);
  }
}

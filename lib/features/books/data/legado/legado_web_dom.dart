import 'dart:collection';
import 'dart:convert';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../../domain/book.dart';
import 'legado_replay.dart';
import 'legado_script.dart';
import 'legado_script_budget.dart';

final class LegadoResourceMatch implements Exception {
  const LegadoResourceMatch(this.url);
  final String url;
}

/// Handles only a disposable HTML tree. No app state, credentials or platform
/// objects are exposed to scripts. Handles are valid for this render only.
final class LegadoPageDom {
  LegadoPageDom(
    this.base,
    this.document,
    this.resources, {
    this.pattern,
    this.navigationOnly = false,
    LegadoReplay? replay,
  }) : _replay = replay ?? LegadoReplay() {
    budget.checkNode(document);
    handle(document);
  }

  static const maxResources = 4;
  final LegadoReplay _replay;
  final Uri base;
  final dom.Document document;
  final Map<String, String> resources;
  final RegExp? pattern;
  final bool navigationOnly;
  final injected = Queue<dom.Element>();
  final started = Set<dom.Element>.identity();
  int _candidateCount = 0;

  bool attached(dom.Node node) {
    dom.Node? parent = node;
    for (var i = 0; i <= LegadoScriptBudget.maxDepth && parent != null; i++) {
      if (identical(parent, document)) return true;
      parent = parent.parentNode;
    }
    return false;
  }

  void _match(Uri uri, {bool navigation = false}) {
    if (navigation != navigationOnly) return;
    final expression = pattern;
    if (expression == null || uri.toString().length > 2048) return;
    if (++_candidateCount > 4096) throw const FormatException('动态页面资源过多');
    final url = uri.toString();
    if (expression.matchAsPrefix(url) != null &&
        legadoUserPage(base, base, url) == uri) {
      throw LegadoResourceMatch(url);
    }
  }

  // A navigation is only a candidate. Never visit it, even if its
  // pattern fails, and never return a resource as a navigation or vice versa.
  void navigate(String address) {
    if (!navigationOnly ||
        address.isEmpty ||
        address.length > 2048 ||
        address.startsWith('#') ||
        address.contains(RegExp(r'[\x00-\x1f\\]'))) {
      return;
    }
    final Uri target;
    try {
      target = base.resolve(address.trim());
    } on FormatException {
      return;
    }
    if (!target.isScheme('https') ||
        !target.hasAuthority ||
        target.userInfo.isNotEmpty ||
        target.origin != base.origin ||
        target.hasFragment ||
        target == base) {
      return;
    }
    _match(target, navigation: true);
  }

  // Passive elements are observed, never downloaded by this bridge.
  void observe(dom.Element element) {
    if (pattern == null || navigationOnly) return;
    final key = switch (element.localName) {
      'img' ||
      'video' ||
      'audio' ||
      'source' ||
      'track' ||
      'embed' ||
      'iframe' => 'src',
      'link'
          when const {
            'stylesheet',
            'preload',
            'modulepreload',
            'icon',
          }.contains(element.attributes['rel']?.toLowerCase()) =>
        'href',
      'object' => 'data',
      _ => null,
    };
    if (key == null) return;
    final address = element.attributes[key]?.trim();
    if (address == null || address.isEmpty || address.length > 4096) return;
    final Uri uri;
    try {
      uri = base.resolve(address).removeFragment();
    } on FormatException {
      return;
    }
    if (uri != base &&
        uri.scheme == 'https' &&
        uri.hasAuthority &&
        uri.userInfo.isEmpty &&
        uri.origin == base.origin) {
      _match(uri);
    }
  }

  void _added(dom.Node node, {required bool scripts}) {
    if (node is! dom.Element || !attached(node)) return;
    void consider(dom.Element tag) {
      if (tag.localName == 'script' && scripts) {
        if (!started.contains(tag) &&
            ((tag.attributes['src'] ?? '').isNotEmpty || tag.text.isNotEmpty)) {
          if (injected.length >= 48) throw const FormatException('动态脚本过多');
          injected.add(tag);
        }
      } else {
        observe(tag);
      }
    }

    consider(node);
    if (pattern != null || scripts) {
      for (final tag in node.querySelectorAll(
        pattern == null ? 'script' : resourceSelector,
      )) {
        consider(tag);
      }
    }
  }

  static const resourceSelector =
      'script,img,video,audio,source,track,embed,iframe,link,object';
  final budget = LegadoScriptBudget();
  final _nodes = <dom.Node>[];
  final _handles = Map<dom.Node, int>.identity();
  Object? failure;
  int _calls = 0;
  int revision = 0;
  bool get changed => revision != 0;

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
    _match(uri);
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
      case 'random':
        return _replay.random();
      case 'load':
        return resource(key);
      case 'navigate':
        navigate(key);
        return null;
      case 'resolve':
        try {
          return base.resolve(key).toString();
        } on FormatException {
          return key;
        }
      case 'attached':
        return attached(node);
      case 'matches':
        if (el == null || key.isEmpty || key.length > 512) return false;
        final parent = el.parentNode;
        try {
          if (parent is dom.Element) {
            return parent.querySelectorAll(key).contains(el);
          }
          if (parent is dom.Document) {
            return parent.querySelectorAll(key).contains(el);
          }
          final fragment = dom.DocumentFragment()..append(el.clone(false));
          return fragment.querySelector(key) != null;
        } on FormatException {
          return false;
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
          if (el != null &&
              const {'src', 'href', 'rel', 'data'}.contains(key)) {
            if (el.localName == 'img') {
              observe(el);
            } else if (el.localName == 'script') {
              _added(el, scripts: true);
            } else if (pattern != null && attached(el)) {
              observe(el);
            }
          }
        }
      case 'putText':
        node.text = key;
        if (el?.localName == 'script') _added(node, scripts: true);
      case 'putHtml':
        el?.innerHtml = key;
        if (pattern != null) _added(node, scripts: false);
      case 'remove':
        // html's Node.remove delegates to ListProxy.remove, which keeps
        // parentNode. removeAt also detaches the parent reference.
        final siblings = node.parentNode?.nodes;
        final index = siblings?.indexOf(node) ?? -1;
        if (index >= 0) siblings!.removeAt(index);
      case 'insert':
        final child = _node(arg);
        if (el == null || child == document) return false;
        final before = value == null ? null : _node(value);
        if (before != null && before.parentNode != el) return false;
        _insert(el, child, before);
        _added(child, scripts: true);
      case 'writeLimit':
        throw const FormatException('动态页面写入次数或内容超过限制');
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
          _added(item, scripts: true);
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
          if (pattern != null) _added(item, scripts: false);
        }
      default:
        throw const FormatException('不支持该动态页面操作');
    }
    revision++;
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

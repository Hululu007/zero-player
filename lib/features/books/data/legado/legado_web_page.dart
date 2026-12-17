import 'dart:convert';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../../domain/legado_web_options.dart';
import 'legado_script_stub.dart'
    if (dart.library.ui) 'legado_script_flutter.dart'
    as engine;
import 'legado_rules.dart' show legadoRegex;
import 'legado_replay.dart';
import 'legado_web_dom.dart';
import 'legado_web_ready.dart';

/// This runs in the existing killable worker. It has no connection to a
/// browser profile. Document requests are replayed by the guarded client.
String renderLegadoPage(
  Uri uri,
  String raw,
  LegadoWebOptions options,
  Map<String, String> resources, {
  required LegadoReplay replay,
  String redirect = '',
  LegadoWebTarget? target,
  Map<String, String> rules = const {},
  ({String result, List<Object?> fields})? rule,
}) {
  final doc = html.parse(raw);
  final pattern = options.addressPattern;
  if (pattern.length > 4096) throw const FormatException('章节资源匹配规则过长');
  final bridge = LegadoPageDom(
    uri,
    doc,
    resources,
    replay: replay,
    pattern: pattern.isEmpty ? null : legadoRegex(pattern, whole: true),
    navigationOnly: options.navigation,
  );
  if (redirect.isNotEmpty) {
    bridge.navigate(redirect);
    throw const FormatException('本站跳转地址与规则不匹配');
  }
  final tags = doc.querySelectorAll(
    options.sourceRegex.isEmpty ? 'script' : LegadoPageDom.resourceSelector,
  );
  final load = doc.body?.attributes['onload'];
  final extraction = options.script;
  if (!options.navigation &&
      load == null &&
      extraction.isEmpty &&
      !tags.any((e) => e.localName == 'script')) {
    if (pattern.isEmpty) return raw;
    for (final tag in tags) {
      bridge.observe(tag);
    }
    throw const FormatException('没有找到匹配的章节资源');
  }
  final scripts = _PageScripts(bridge, tags, load);
  final location = jsonEncode({
    'href': uri.toString(),
    'origin': uri.origin,
    'protocol': '${uri.scheme}:',
    'host': uri.authority,
    'hostname': uri.host,
    'port': uri.hasPort ? '${uri.port}' : '',
    'pathname': uri.path,
    'search': uri.hasQuery ? '?${uri.query}' : '',
    'hash': '',
  });
  final delay = options.delayMs == 0 && options.script.isEmpty
      ? 900
      : options.delayMs;
  final ready = options.delayMs == 0 && extraction.isEmpty && pattern.isEmpty
      ? legadoWebReady(target, rules, doc)
      : null;
  var checkedRevision = -1;
  bool loaded() {
    // An interval doing no DOM work cannot make a missing field appear.
    if (checkedRevision == bridge.revision) return false;
    checkedRevision = bridge.revision;
    return ready!();
  }

  String? result;
  try {
    result = engine.evaluateLegadoPage(
      'const __zpEpoch=${replay.now()}, __zpLocation=$location,'
      '__zpNavigation=${options.navigation},__zpWatch=${pattern.isNotEmpty};',
      scripts.steps,
      extraction,
      delay + 100,
      pattern.isNotEmpty,
      bridge.call,
      () => bridge.failure != null,
      ready: ready == null ? null : loaded,
      ruleSetup: rule == null
          ? null
          : 'globalThis.result=${jsonEncode(rule.result)};'
                'const __zpFields=${jsonEncode(rule.fields)};',
    );
  } on Object {
    if (bridge.failure case final Object error) throw error;
    rethrow;
  }
  if (bridge.failure case final Object error) throw error;
  if (options.navigation) throw const FormatException('没有找到匹配的本站跳转地址');
  if (pattern.isNotEmpty) throw const FormatException('没有找到匹配的章节资源');
  if (result != null) return result;
  if (!bridge.changed) return raw;
  bridge.budget.checkNode(doc);
  return doc.documentElement?.outerHtml ?? raw;
}

typedef _Step = ({int id, String code, bool external});

/// Resolve external scripts when their turn arrives. In particular, an
/// earlier inline script can find the requested resource before later tags.
/// A script inserted by a callback runs before the next timer is advanced.
final class _PageScripts {
  _PageScripts(this.bridge, this.initial, this.load);
  final LegadoPageDom bridge;
  final List<dom.Element> initial;
  final String? load;
  bool _first = true;
  int _size = 0, _count = 0;

  _Step? _step(dom.Element tag) {
    if (!bridge.attached(tag)) return null;
    if (tag.localName != 'script') {
      bridge.observe(tag);
      return null;
    }
    if (!bridge.started.add(tag)) return null;
    final type = (tag.attributes['type'] ?? '')
        .split(';')
        .first
        .trim()
        .toLowerCase();
    if (!const {
      '',
      'text/javascript',
      'application/javascript',
      'application/ecmascript',
      'text/ecmascript',
    }.contains(type)) {
      return null;
    }
    final address = tag.attributes['src']?.trim() ?? '';
    final code = address.isEmpty ? tag.text : bridge.resource(address) ?? '';
    if (address.isEmpty && code.trim().isEmpty) return null;
    _size += code.length;
    if (++_count > 48 || _size > 2 * 1024 * 1024) {
      throw const FormatException('页面脚本超过限制');
    }
    return (id: bridge.handle(tag), code: code, external: address.isNotEmpty);
  }

  Iterable<_Step> _inserted() sync* {
    while (bridge.injected.isNotEmpty) {
      final step = _step(bridge.injected.removeFirst());
      if (step != null) yield step;
    }
  }

  Iterable<_Step> steps() sync* {
    try {
      if (_first) {
        _first = false;
        final deferred = <_Step>[];
        for (final tag in initial) {
          final step = _step(tag);
          if (step == null) continue;
          if (step.external && tag.attributes.containsKey('defer')) {
            deferred.add(step);
          } else {
            yield step;
            yield* _inserted();
          }
        }
        yield (id: 0, code: '__zpPage.interactive()', external: false);
        yield* _inserted();
        for (final step in deferred) {
          yield step;
          yield* _inserted();
        }
        if (load != null && load!.isNotEmpty) {
          yield (
            id: 0,
            code: 'addEventListener("load",function(event){\n$load\n})',
            external: false,
          );
        }
      }
      yield* _inserted();
    } on Object catch (error) {
      bridge.failure ??= error;
      rethrow;
    }
  }
}

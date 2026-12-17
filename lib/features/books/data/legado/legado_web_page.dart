import 'dart:convert';
import 'package:html/parser.dart' as html;

import '../../domain/legado_web_options.dart';
import 'legado_script_stub.dart'
    if (dart.library.ui) 'legado_script_flutter.dart'
    as engine;
import 'legado_web_bridge.dart';
import 'legado_web_dom.dart';

/// This runs in the existing killable worker. It has no connection to a
/// browser profile. Document requests are replayed by the guarded client.
String renderLegadoPage(
  Uri uri,
  String raw,
  LegadoWebOptions options,
  Map<String, String> resources,
) {
  final doc = html.parse(raw);
  final bridge = LegadoPageDom(uri, doc, resources);
  final scripts = <({int id, String code})>[];
  var size = 0;
  final deferred = <({int id, String code})>[];
  for (final tag in doc.querySelectorAll('script')) {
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
      continue;
    }
    final address = tag.attributes['src']?.trim() ?? '';
    final text = address.isEmpty ? tag.text : bridge.resource(address) ?? '';
    if (text.trim().isEmpty) continue;
    size += text.length;
    if (scripts.length + deferred.length >= 48 || size > 2 * 1024 * 1024) {
      throw const FormatException('页面脚本超过限制');
    }
    final script = (id: bridge.handle(tag), code: text);
    if (address.isNotEmpty && tag.attributes.containsKey('defer')) {
      deferred.add(script);
    } else {
      scripts.add(script);
    }
  }
  scripts.addAll(deferred);
  final load = doc.body?.attributes['onload'];
  if (load != null && load.isNotEmpty) {
    scripts.add((
      id: 0,
      code: 'addEventListener("load",function(event){\n$load\n})',
    ));
  }
  if (scripts.isEmpty && options.script.isEmpty) return raw;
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
  String? result;
  try {
    result = engine.evaluateLegadoPage(
      'const __zpLocation=$location;\n$legadoPageBridge',
      scripts,
      options.script,
      delay + 100,
      bridge.call,
      () => bridge.failure != null,
    );
  } on Object {
    if (bridge.failure case final Object error) throw error;
    rethrow;
  }
  if (bridge.failure case final Object error) throw error;
  if (result != null) return result;
  if (!bridge.changed) return raw;
  bridge.budget.checkNode(doc);
  return doc.documentElement?.outerHtml ?? raw;
}

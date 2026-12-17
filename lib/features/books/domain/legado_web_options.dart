import 'dart:convert';

/// Rendering options travel with saved requests but do not change the
/// identity of an HTTP resource already present on a shelf or in a queue.
final class LegadoWebOptions {
  const LegadoWebOptions(
    this.script,
    this.delayMs, {
    this.sourceRegex = '',
    this.overrideUrlRegex = '',
  }) : assert(sourceRegex == '' || overrideUrlRegex == '');

  // Address matchers come only from a reviewed page call or chapter
  // renderer. Never persist them or accept them as request options.
  final String sourceRegex, overrideUrlRegex;
  bool get navigation => overrideUrlRegex.isNotEmpty;
  String get addressPattern => navigation ? overrideUrlRegex : sourceRegex;
  final String script;
  final int delayMs;

  static LegadoWebOptions? parse(Map options) {
    final flag = options['webView'];
    if (flag == null || flag == false || flag == '' || flag == 'false') {
      return null;
    }
    final script = options['webJs'];
    if (script != null &&
        (script is! String ||
            script.length > 16384 ||
            script.contains('\x00'))) {
      throw const FormatException('页面提取脚本格式无效或过长');
    }
    final delay = int.tryParse('${options['webViewDelayTime'] ?? 0}') ?? 0;
    return LegadoWebOptions(
      (script as String?)?.trim() ?? '',
      delay.clamp(0, 10000),
    );
  }

  Map<String, Object> toJson() => {
    'webView': true,
    if (script.isNotEmpty) 'webJs': script,
    if (delayMs > 0) 'webViewDelayTime': delayMs,
  };
}

String legadoResourceIdentity(Uri uri, String reference) {
  if (reference.isEmpty) return uri.toString();
  if (!reference.contains('"webView":true') ||
      !reference.startsWith('$uri,{')) {
    return reference;
  }
  try {
    final raw = jsonDecode(reference.substring(uri.toString().length + 1));
    if (raw is! Map || raw['webView'] != true) return reference;
    raw.remove('webView');
    raw.remove('webJs');
    raw.remove('webViewDelayTime');
    return raw.isEmpty ? '$uri' : '$uri,${jsonEncode(raw)}';
  } on FormatException {
    return reference;
  }
}

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:enough_convert/gbk.dart';

import '../../../../core/network/document_encoding.dart';
import '../../../sources/data/jsonc_decoder.dart';
import '../../domain/book.dart';
import '../../domain/legado_source.dart';
import '../../domain/legado_web_options.dart';
import 'legado_encoding.dart';

part 'legado_post_template.dart';

final _optionsStart = RegExp(r',\s*\{(?!\{)');
final _placeholders = RegExp(r'\{\{(.*?)\}\}', dotAll: true);
final _staticPlaceholder = RegExp(
  r'^(?:key|baseUrl|source\.(?:getKey\(\)|key|bookSourceUrl)|encodeURIComponent\(key\)|java\.encodeURI\(key\)|\(?page(?:[+-]\d+)?\)?(?:\*\d+)?)$',
);

bool needsLegadoExpression(String rule) => _placeholders
    .allMatches(rule)
    .any(
      (m) => !_staticPlaceholder.hasMatch(m[1]!.replaceAll(RegExp(r'\s+'), '')),
    );

// Old exports occasionally omit the comma before a method option or
// delimit a charset-only option with angle brackets. Limit repairs to the
// final options object. Page choices such as <,2> are unrelated.
final _methodOption = RegExp(
  r"""(?<!\{)\{\s*["']?method["']?\s*:\s*["'](?:GET|POST)["']\s*\}\s*$""",
  caseSensitive: false,
);
final _charsetOption = RegExp(
  r""",\s*<\s*(["']charset["']\s*:\s*["'][\w-]+["'])\s*>\s*$""",
  caseSensitive: false,
);

String _requestSyntax(String rule) {
  if (rule.contains(_optionsStart)) return rule;
  if (rule.endsWith('}')) {
    final marker = _methodOption.firstMatch(rule);
    if (marker != null && marker.start > 0) {
      return rule.replaceRange(marker.start, marker.start, ',');
    }
  }
  if (rule.endsWith('>')) {
    return rule.replaceFirstMapped(_charsetOption, (m) => ',{${m[1]}}');
  }
  return rule;
}

String legadoAddressPart(String rule) {
  rule = _requestSyntax(rule);
  final index = rule.indexOf(_optionsStart);
  return (index == -1 ? rule : rule.substring(0, index)).trim();
}

Object? decodeLegadoJson(String input) {
  try {
    return jsonDecode(input);
  } on FormatException {
    // Android's JSON reader also accepts quoted strings and unquoted keys.
    final tokens = RegExp(
      r"""'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|“(?:true|false)”|(?<![\w-])[A-Za-z_][\w-]*(?=\s*:)""",
    );
    final normalized = input.replaceAllMapped(tokens, (match) {
      final value = match[0]!;
      if (value.startsWith('"')) return value;
      // Some older URL options use webView:“true”. Only repair a
      // stand-alone token, never smart quotes inside a script or body.
      if (value.startsWith('“')) return value.substring(1, value.length - 1);
      if (!value.startsWith("'")) return jsonEncode(value);
      return jsonEncode(
        value.substring(1, value.length - 1).replaceAll(r"\'", "'"),
      );
    });
    return decodeJsonc(normalized);
  }
}

final _tokens = RegExp(
  r"""'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|\{\{(.*?)\}\}""",
  dotAll: true,
);
final _siteVariable = RegExp(
  r'\{\{\s*(?:baseUrl|source\.(?:getKey\(\)|key|bookSourceUrl))\s*\}\}',
);
final _pageExpression = RegExp(r'^\(?page(?:([+-])(\d+))?\)?(?:\*(\d+))?$');

int? _pageValue(String expression, int page) {
  final match = _pageExpression.firstMatch(expression);
  if (match == null) return null;
  final offset = int.tryParse(match[2] ?? '') ?? 0;
  final factor = int.tryParse(match[3] ?? '') ?? 1;
  return (page + (match[1] == '-' ? -offset : offset)) * factor;
}

final _looseOptions = RegExp(
  r"""'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|;(?=\s*["']?\w+["']?\s*:)""",
);
Object? _decodeOptions(String raw) {
  try {
    return decodeLegadoJson(raw);
  } on FormatException {
    // A broken export writes an HTML form identifier as the only option
    // for a GET. There is no HTTP request body for that method.
    if (RegExp(
      r'^\s*\{\s*"body"\s*:\s*"id"\s*=\s*"[\w.-]+"\s*\}\s*$',
    ).hasMatch(raw)) {
      return const {};
    }
    // The legacy Android reader accepts semicolons between keys. Some
    // exports wrap long form values on a second line after an ampersand.
    final normalized = raw.replaceAllMapped(_looseOptions, (m) {
      final token = m[0]!;
      if (token == ';') return ',';
      return token.replaceAll(RegExp(r'&[ \t]*[\r\n]+[ \t]*'), '&');
    });
    if (normalized == raw) rethrow;
    return decodeLegadoJson(normalized);
  }
}

// Quoted page expressions stay strings. Unquoted ones are JSON numbers.
Object? _requestObject(String raw, int page) {
  if (!raw.contains('{{')) return _decodeOptions(raw);
  final normalized = raw.replaceAllMapped(_tokens, (match) {
    final code = match[1];
    if (code == null) return match[0]!;
    final number = _pageValue(code.replaceAll(RegExp(r'\s+'), ''), page);
    return number?.toString() ?? jsonEncode(match[0]!);
  });
  return _decodeOptions(normalized);
}

Map<String, String> legadoHeaders(
  Object? raw,
  Uri base, {
  bool allowXmlHttpRequest = false,
}) {
  if (raw is String) {
    // A JS program is evaluated separately, never reparsed as loose JSON.
    // Keep JSONC's optional leading comments.
    if (raw.length > 64 * 1024) return const {};
    final text = raw.trimLeft();
    if (!text.startsWith('{') &&
        !text.startsWith('//') &&
        !text.startsWith('/*')) {
      return const {};
    }
    try {
      raw = decodeLegadoJson(text);
    } on FormatException {
      return const {};
    }
  }
  if (raw is! Map) return const {};
  final names = {
    'user-agent': 'User-Agent',
    'accept': 'Accept',
    'accept-language': 'Accept-Language',
    if (allowXmlHttpRequest) 'x-requested-with': 'X-Requested-With',
    'referer': 'Referer',
    'origin': 'Origin',
  };
  final headers = <String, String>{};
  for (final entry in raw.entries) {
    final name = names['${entry.key}'.toLowerCase()];
    final rawValue = entry.value;
    if (rawValue is! String) continue;
    final value = (name == 'Origin' || name == 'Referer')
        ? rawValue.replaceAll(_siteVariable, base.toString())
        : rawValue;
    if (name == null ||
        value.isEmpty ||
        value.length > 1024 ||
        RegExp(
          r'[\x00-\x1f\x7f]|\{\{|@js:|<js>',
          caseSensitive: false,
        ).hasMatch(value)) {
      continue;
    }
    if (name == 'Referer' || name == 'Origin') {
      try {
        final referer = legacyBookUri(Uri.parse(value));
        if (referer.host != base.host) continue;
        headers[name] = name == 'Origin'
            ? referer.origin
            : Uri(
                scheme: 'https',
                host: referer.host,
                path: referer.path.isEmpty ? '/' : referer.path,
              ).toString();
      } on FormatException {
        continue;
      }
    } else {
      headers[name] = value;
    }
  }
  return headers;
}

// EncoderUtils.escape works on UTF-16 code units. Carry the literal %u
// through Uri/form encoding so the endpoint receives the escaped argument.
String legadoEscape(String input) {
  final out = StringBuffer();
  for (final unit in input.codeUnits) {
    if (unit >= 48 && unit <= 57 ||
        unit >= 65 && unit <= 90 ||
        unit >= 97 && unit <= 122) {
      out.writeCharCode(unit);
    } else {
      out.write(
        unit < 16
            ? '%0'
            : unit < 256
            ? '%'
            : '%u',
      );
      out.write(unit.toRadixString(16));
    }
  }
  return out.toString();
}

// Match whole script literals to the immutable source, never to addresses
// supplied by a response or a stored request alone. Resolve templates in
// request data only. Substituting a site field into JS would turn it into code.
final _scripts = Expando<Map<String, Set<String>>>();

Map<String, Set<String>> _declaredScripts(LegadoSource spec) {
  final scripts = <String, Set<String>>{'js': {}, 'bodyJs': {}};
  for (final raw in spec.urlRules.where(LegadoSource.declaresUrlScript)) {
    final start = raw.indexOf(_optionsStart);
    if (start < 0) continue;
    try {
      final options = _requestObject(raw.substring(start + 1), 1);
      if (options is! Map) continue;
      for (final entry in scripts.entries) {
        final script = options[entry.key];
        if (script is String &&
            script.trim().isNotEmpty &&
            script.length <= 16384 &&
            !script.contains('\x00') &&
            !script.contains('{{')) {
          entry.value.add(script);
        }
      }
    } on FormatException {
      // A dynamically assembled options object declares no script.
    }
  }
  return scripts;
}

bool declaredLegadoUrlScript(BookSource source, String name, Object? code) {
  final spec = source.legado;
  if (code is! String ||
      source.kind != BookKind.text ||
      spec == null ||
      !spec.usesUrlScripts) {
    return false;
  }
  final scripts = _scripts[spec] ??= _declaredScripts(spec);
  return scripts[name]?.contains(code) == true;
}

// Book and chapter records retain a compact reference, never program text.
String _bodyId(String code) => sha256.convert(utf8.encode(code)).toString();

String _responseScript(BookSource source, Map options) {
  final raw = options['bodyJs'];
  if (declaredLegadoUrlScript(source, 'bodyJs', raw)) return raw as String;
  final id = options['_zpBodyId'];
  if (id == null) return '';
  final spec = source.legado;
  if (source.kind == BookKind.text && spec != null && spec.usesUrlScripts) {
    final scripts = _scripts[spec] ??= _declaredScripts(spec);
    for (final script in scripts['bodyJs']!) {
      if (_bodyId(script) == id) return script;
    }
  }
  throw const FormatException('响应脚本已更新，请刷新目录');
}

(String, Encoding) _requestCharset(Map options) {
  final charset = '${options['charset'] ?? 'utf-8'}'
      .trim()
      .toLowerCase()
      .replaceAll('_', '-');
  final encoding = switch (charset) {
    '' || 'escape' || 'utf-8' || 'utf8' => utf8,
    'gbk' || 'gb2312' || 'gb-2312' || 'gb18030' || 'cp936' => gbk,
    'ascii' => ascii,
    'latin1' || 'iso-8859-1' => latin1,
    _ =>
      legadoCharsets[charset] ??
          (throw const FormatException('搜索 URL 使用不支持的字符集')),
  };
  return (charset, encoding);
}

typedef LegadoUrlRewrite = String? Function(String code, String address);

final class LegadoRequest {
  LegadoRequest._(
    this.uri,
    this.headers,
    this._specificHeaders,
    this.encoding,
    this.web,
    this.formFields,
    this.json, {
    this.zip = false,
    this.bodyScript = '',
  });

  factory LegadoRequest.chapter(BookSource source, String value) {
    final site = source.legado?.chapterSite;
    if (site == null ||
        value.length > 2048 ||
        value.contains('..') ||
        value.contains(r'\') ||
        value.contains('%') ||
        value.contains('#') ||
        !RegExp(r'^https?://[a-zA-Z0-9.-]+/[\w./?&=-]+$').hasMatch(value)) {
      throw const FormatException('正文地址不符合已确认的路径');
    }
    final uri = legacyBookUri(Uri.parse(value));
    if (!site.accepts(uri)) throw const FormatException('正文地址不符合已确认的路径');
    return LegadoRequest._(uri, const {}, const {}, utf8, null, null, null);
  }

  factory LegadoRequest.parse(
    BookSource source,
    Uri base,
    String rule, {
    String key = '',
    int page = 1,
    bool media = false,
    Uri Function(Uri target)? resolveGbkSearchPath,
    String Function(String)? evaluate,
    LegadoUrlRewrite? rewrite,
  }) {
    rule = _requestSyntax(rule);
    final start = rule.indexOf(_optionsStart);
    final options = start == -1
        ? const {}
        : _requestObject(rule.substring(start + 1), page);
    if (options is! Map) throw const FormatException('Legado URL 请求选项无效');
    final (charset, encoding) = _requestCharset(options);
    final web =
        source.kind == BookKind.text &&
            !media &&
            source.legado?.requestsWebView == true
        ? LegadoWebOptions.parse(options)
        : null;
    final zip =
        !media &&
        source.kind == BookKind.text &&
        source.legado?.usesZip == true &&
        options['type']?.toString().trim().toLowerCase() == 'zip';
    if (zip && web != null) throw const FormatException('ZIP 请求不支持网页渲染');
    final String method = '${options['method'] ?? 'GET'}'.toUpperCase();
    String encodedValue(String value) => charset == 'escape'
        ? encodeDocumentComponent(legadoEscape(value), utf8)
        : encodeDocumentComponent(value, encoding);
    final address = _render(
      legadoAddressPart(rule),
      key: encodedValue(key),
      page: page,
      base: base,
      endpoint: source.endpoint,
      evaluate: evaluate == null
          ? null
          : (code) {
              final value = evaluate(code);
              if (RegExp(
                    r'^(?:java\.encodeURI|encodeURIComponent)\(',
                  ).hasMatch(code) &&
                  !RegExp(r'[?&#/\\]').hasMatch(value)) {
                return value;
              }
              if (code == 'source.getKey()' ||
                  code == 'source.key' ||
                  code == 'source.bookSourceUrl') {
                return value;
              }
              return encodedValue(value);
            },
    );
    if (address.trim().isEmpty || address.startsWith('#')) {
      throw const FormatException('Legado 请求地址为空');
    }
    var uri =
        resolveGbkSearchPath != null &&
            encoding == gbk &&
            method == 'GET' &&
            !media &&
            web == null
        ? resolveGbkSearchPath(base.resolve(address.trim()))
        : source.resolve(base, address, media: media);
    final canApply = !media && !zip && uri.origin == source.endpoint.origin;
    final js = options['js'];
    if (canApply && declaredLegadoUrlScript(source, 'js', js)) {
      if (rewrite == null) throw const FormatException('请求地址脚本需要先在书源中执行');
      final url = rewrite(js as String, uri.toString());
      if (url != null) {
        if (url.trim().isEmpty ||
            url.length > 4096 ||
            url.contains(_optionsStart)) {
          throw const FormatException('请求地址脚本返回的地址无效');
        }
        final next = source.resolve(base, url);
        if (uri.origin != next.origin) {
          throw const FormatException('请求地址脚本不能更改站点');
        }
        uri = next;
      }
    }
    final bodyScript = canApply && web == null
        ? _responseScript(source, options)
        : '';
    final specificHeaders = legadoHeaders(
      options['headers'] ?? options['header'],
      source.endpoint,
      allowXmlHttpRequest: true,
    );
    final headers = {
      ...legadoHeaders(source.legado?.headers, source.endpoint),
      ...specificHeaders,
    };
    if (method == 'GET') {
      return LegadoRequest._(
        uri,
        headers,
        specificHeaders,
        encoding,
        web,
        null,
        null,
        zip: zip,
        bodyScript: bodyScript,
      );
    }
    if (method != 'POST') throw const FormatException('Legado 仅支持 GET 和 POST');
    final body = options['body'];
    final raw = body is String ? body.trim() : '';
    final dynamicJson =
        raw.startsWith('{{') &&
        raw.endsWith('}}') &&
        raw.substring(2).trimLeft().startsWith('JSON.stringify(');
    final literal = dynamicJson || options['_zpLiteral'] == true;
    final Object? object;
    if (dynamicJson) {
      if (evaluate == null) throw const FormatException('请求体需要先执行书源表达式');
      final text = evaluate(raw.substring(2, raw.length - 2).trim());
      object = jsonDecode(text);
      if (object is! Map && object is! List) {
        throw const FormatException('请求体表达式应返回 JSON 对象或数组');
      }
    } else if (raw.startsWith('{') || raw.startsWith('[')) {
      object = _requestObject(raw, page);
    } else {
      object = body;
    }
    if (object is Map || object is List) {
      final rendered = _renderJson(
        object,
        key,
        page,
        base,
        source.endpoint,
        0,
        evaluate,
        literal,
      );
      return LegadoRequest._(
        uri,
        headers,
        specificHeaders,
        encoding,
        web,
        null,
        rendered,
        zip: zip,
        bodyScript: bodyScript,
      );
    }
    if (body is! String && body != null) {
      throw const FormatException('Legado POST 请求体无效');
    }
    // Only split delimiters from the rule. Raw or decoded placeholder
    // values (including &, +, =, and another template) are always data.
    final form = <(String, String?)>[];
    try {
      final encoded = _render(
        body as String? ?? '',
        key: key,
        page: page,
        base: base,
        endpoint: source.endpoint,
        evaluate: evaluate,
        formEncoding: encoding,
      );
      String decode(String text) {
        final value = Uri.decodeQueryComponent(
          text.replaceAllMapped(
            RegExp(r'[^\x00-\x7f]+|%(?![0-9a-fA-F]{2})'),
            (m) => encodeDocumentComponent(m[0]!, encoding),
          ),
          encoding: encoding,
        );
        return charset == 'escape' ? legadoEscape(value) : value;
      }

      for (final pair in encoded.split('&')) {
        if (pair.isEmpty) continue;
        if (form.length >= 40) throw const FormatException('Legado 表单字段过多');
        final split = pair.indexOf('=');
        final name = decode(split < 0 ? pair : pair.substring(0, split));
        if (name.isEmpty) throw const FormatException('Legado 表单字段名为空');
        form.add((name, split < 0 ? null : decode(pair.substring(split + 1))));
      }
    } on ArgumentError {
      throw const FormatException('Legado 表单字段编码无效');
    }
    return LegadoRequest._(
      uri,
      headers,
      specificHeaders,
      encoding,
      web,
      List.unmodifiable(form),
      null,
      zip: zip,
      bodyScript: bodyScript,
    );
  }

  final Uri uri;
  final Map<String, String> headers;
  final Map<String, String> _specificHeaders;
  final Encoding encoding;
  final LegadoWebOptions? web;
  final bool zip;
  final String bodyScript;
  final List<(String, String?)>? formFields;
  // A name-only projection is sufficient for checking sensitive field
  // names. Submission and category filters must retain all occurrences.
  late final Map<String, String>? form = formFields == null
      ? null
      : Map.unmodifiable({
          for (final (name, value) in formFields!) name: value ?? '',
        });
  bool get simpleForm =>
      formFields == null ||
      (formFields!.length == form!.length &&
          formFields!.every((pair) => pair.$2 != null));
  final Object? json;

  // URL options override the source defaults and are the only headers
  // included in the saved request reference.
  Map<String, String> withSourceHeaders(Map<String, String> defaults) =>
      defaults.isEmpty
      ? headers
      : {...headers, ...defaults, ..._specificHeaders};

  bool get hasRequestHeaders => _specificHeaders.isNotEmpty;
  late final String reference = _reference();

  String get resourceKey => legadoResourceIdentity(uri, reference);

  String get targetKey => reference.isEmpty ? '$uri' : reference;

  String _reference() {
    if (!zip &&
        bodyScript.isEmpty &&
        _specificHeaders.isEmpty &&
        form == null &&
        json == null &&
        web == null) {
      return '';
    }
    final data = formFields;
    final body = data == null ? json : encodeDocumentFormFields(data, encoding);
    return '$uri,${jsonEncode({if (zip) 'type': 'zip', if (bodyScript.isNotEmpty) '_zpBodyId': _bodyId(bodyScript), if (_specificHeaders.isNotEmpty) 'headers': _specificHeaders, if (body != null) 'method': 'POST', 'body': ?body, if (json != null && _containsTemplate(json!)) '_zpLiteral': true, if (data != null && encoding != utf8) 'charset': encoding.name, ...?web?.toJson()})}';
  }
}

bool _containsTemplate(Object value) {
  final text = jsonEncode(value);
  return text.contains('{{') || text.contains('<');
}

Object? _renderJson(
  Object? data,
  String key,
  int page,
  Uri base,
  Uri endpoint,
  int depth,
  String Function(String)? evaluate,
  bool literal,
) {
  if (depth > 12) throw const FormatException('Legado 请求体嵌套过深');
  return switch (data) {
    String value =>
      literal
          ? value
          : _render(
              value,
              key: key,
              page: page,
              base: base,
              endpoint: endpoint,
              evaluate: evaluate,
            ),
    Map value => <String, Object?>{
      for (final entry in value.entries)
        entry.key as String: _renderJson(
          entry.value,
          key,
          page,
          base,
          endpoint,
          depth + 1,
          evaluate,
          literal,
        ),
    },
    List value =>
      value
          .map(
            (item) => _renderJson(
              item,
              key,
              page,
              base,
              endpoint,
              depth + 1,
              evaluate,
              literal,
            ),
          )
          .toList(),
    _ => data,
  };
}

String _render(
  String input, {
  required String key,
  required int page,
  required Uri base,
  required Uri endpoint,
  String Function(String)? evaluate,
  Encoding? formEncoding,
}) {
  final paging = input.replaceAllMapped(RegExp(r'<([^<>]*)>'), (match) {
    final choices = match[1]!.split(',');
    return choices[(page - 1).clamp(0, choices.length - 1)].trim();
  });
  String resolve(Match match) {
    final expression = match[1]!.replaceAll(RegExp(r'\s+'), '');
    if (const {
      'key',
      'encodeURIComponent(key)',
      'java.encodeURI(key)',
    }.contains(expression)) {
      return key;
    }
    if (expression == 'baseUrl') return '$base';
    if (const {
      'source.getKey()',
      'source.key',
      'source.bookSourceUrl',
    }.contains(expression)) {
      return '$endpoint';
    }
    final number = _pageValue(expression, page);
    if (number != null) return '$number';
    if (evaluate != null) return evaluate(match[1]!.trim());
    throw const FormatException('Legado URL 使用未支持的模板表达式');
  }

  return paging.replaceAllMapped(_placeholders, (match) {
    final value = resolve(match);
    if (formEncoding == null) return value;
    final expression = match[1]!.trim();
    if (evaluate != null &&
        RegExp(
          r'^(?:java\.encodeURI|encodeURIComponent)\(',
        ).hasMatch(expression) &&
        !const {
          'encodeURIComponent(key)',
          'java.encodeURI(key)',
        }.contains(expression.replaceAll(RegExp(r'\s+'), '')) &&
        !value.contains(RegExp(r'[&=]'))) {
      return value;
    }
    return encodeDocumentComponent(value, formEncoding);
  });
}

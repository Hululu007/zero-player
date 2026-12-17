/// Replace Legado placeholders with references to separately marshalled
/// values. Never put a chapter title, capture or URL component into JS code.
String bindLegadoScriptFields(
  String code, {
  required bool captures,
  required String? Function(String token, bool quoted) bind,
}) => _ScriptFields(code, captures, bind).read();

/// A suffix such as @js:result.trim()##ad## is a replacement on the
/// result. Hashes inside JavaScript strings, comments and patterns are data.
int legadoScriptReplacement(String code) {
  if (!code.contains('##')) return -1;
  final scanner = _ScriptFields(code, false, null);
  scanner.read();
  return scanner.pos == code.length ? -1 : scanner.pos;
}

final _fields = RegExp(
  r'\{\{(?:@get:\{[^{}]*\}|[^{}]+)\}\}|@get:\{[^{}]+\}',
  caseSensitive: false,
);
final _capture = RegExp(r'\$\d{1,2}');
final _word = RegExp(r'[a-zA-Z_$][\w$]*');
final _regexAfter = {
  'return',
  'throw',
  'case',
  'delete',
  'void',
  'typeof',
  'yield',
  'await',
  'in',
  'of',
  'instanceof',
};

class _ScriptFields {
  _ScriptFields(this.code, this.captures, this.bind);
  final String code;
  final bool captures;
  final String? Function(String, bool)? bind;
  int pos = 0;

  String? _slot(bool quoted) {
    final c = code[pos];
    final match = c == '{' || c == '@'
        ? _fields.matchAsPrefix(code, pos)
        : c == r'$' && captures
        ? _capture.matchAsPrefix(code, pos)
        : null;
    if (match == null) return null;
    final resolve = bind;
    final ref = resolve == null ? '' : resolve(match[0]!, quoted);
    if (ref != null) pos = match.end;
    return ref;
  }

  String read([int depth = 0]) {
    if (depth > 12) throw const FormatException('脚本字符串嵌套过深');
    var start = pos, braces = 0;
    final output = StringBuffer();
    var regex = true;
    while (pos < code.length) {
      final at = pos;
      final c = code[pos];
      if (bind == null &&
          depth == 0 &&
          c == '#' &&
          code.startsWith('##', pos)) {
        break;
      }
      if (c == '/' && code.startsWith('//', pos)) {
        pos = code.indexOf(RegExp(r'[\r\n]'), pos + 2);
        if (pos < 0) pos = code.length;
        continue;
      }
      if (c == '/' && code.startsWith('/*', pos)) {
        final end = code.indexOf('*/', pos + 2);
        pos = end < 0 ? code.length : end + 2;
        continue;
      }
      if (c == '/' && regex) {
        _skipPattern();
        regex = false;
        continue;
      }
      if (c == "'" || c == '"' || c == '`') {
        output.write(code.substring(start, pos));
        output.write(_string(c, depth));
        start = pos;
        regex = false;
        continue;
      }
      final ref = _slot(false);
      if (ref != null) {
        output
          ..write(code.substring(start, at))
          ..write('($ref)');
        start = pos;
        regex = false;
        continue;
      }
      final word = _word.matchAsPrefix(code, pos);
      if (word != null) {
        pos = word.end;
        regex = _regexAfter.contains(word[0]);
        continue;
      }
      if (c == '{') braces++;
      if (c == '}' && depth > 0 && --braces < 0) break;
      if (c.trim().isNotEmpty) regex = '(,;[=:!&|?{}+-*%^~<>'.contains(c);
      pos++;
    }
    return (output..write(code.substring(start, pos))).toString();
  }

  void _skipPattern() {
    var bracket = false;
    pos++;
    while (pos < code.length) {
      final c = code[pos++];
      if (c == r'\' && pos < code.length) {
        pos++;
        continue;
      }
      if (c == '[') bracket = true;
      if (c == ']') bracket = false;
      if (c == '/' && !bracket || c == '\n' || c == '\r') return;
    }
  }

  String _string(String quote, int depth) {
    final open = pos++;
    final template = quote == '`';
    var start = open;
    final output = StringBuffer();
    while (pos < code.length) {
      final at = pos, c = code[pos];
      if (c == quote) {
        pos++;
        if (output.isEmpty) return code.substring(open, pos);
        output.write(code.substring(start, pos));
        // Parentheses preserve property access and operator precedence.
        return template ? output.toString() : '($output)';
      }
      if (c == r'\') {
        pos += pos + 1 < code.length ? 2 : 1;
        continue;
      }
      if (template && code.startsWith(r'${', pos)) {
        pos += 2;
        output
          ..write(code.substring(start, pos))
          ..write(read(depth + 1));
        if (pos >= code.length) break;
        start = pos++;
        continue;
      }
      final ref = _slot(true);
      if (ref != null) {
        output.write(code.substring(start, at));
        if (template) {
          output
            ..write(r'${')
            ..write(ref)
            ..write('}');
        } else {
          output
            ..write(quote)
            ..write('+$ref+')
            ..write(quote);
        }
        start = pos;
        continue;
      }
      pos++;
    }
    throw const FormatException('脚本字符串未闭合');
  }
}

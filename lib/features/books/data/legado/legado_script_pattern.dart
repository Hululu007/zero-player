/// A source can put a Legado expression inside a JavaScript regex literal.
/// Bind the entire pattern as data. A title with a slash or a newline must
/// never terminate the literal and become JavaScript.
String bindLegadoPatterns(
  String source,
  String Function(String expression) resolve,
  String Function(String pattern) bind,
) {
  if (!source.contains('{{')) return source;
  final out = StringBuffer();
  var start = 0;
  var cursor = 0;
  while (cursor < source.length) {
    final token = _tokens.matchAsPrefix(source, cursor);
    if (token == null) {
      cursor++;
      continue;
    }
    cursor = token.end;
    if (token[1] == null) continue;
    final open = cursor - 1;
    var inClass = false;
    final parts = <(int, int)>[];
    var end = -1;
    for (var i = cursor; i < source.length; i++) {
      final c = source[i];
      if (c == r'\') {
        i++;
        continue;
      }
      if (c == '\n' || c == '\r') break;
      if (c == '[') inClass = true;
      if (c == ']') inClass = false;
      if (inClass) continue;
      if (c == '/') {
        end = i;
        break;
      }
      if (c == '{' && source.startsWith('{{', i)) {
        final stop = source.indexOf('}}', i + 2);
        if (stop < 0 || stop - i > 4096) break;
        if (parts.length >= 32) throw const FormatException('正则模板数量超过限制');
        parts.add((i, stop + 2));
        i = stop + 1;
      }
    }
    if (end < 0) continue;
    cursor = end + 1;
    if (parts.isEmpty) continue;
    final flags = _flags.matchAsPrefix(source, cursor)![0]!;
    cursor += flags.length;
    final pattern = StringBuffer();
    var pos = open + 1;
    for (final (from, to) in parts) {
      pattern.write(source.substring(pos, from));
      pattern.write(resolve(source.substring(from + 2, to - 2).trim()));
      pos = to;
    }
    pattern.write(source.substring(pos, end));
    if (pattern.length > 16384) throw const FormatException('脚本正则表达式过长');
    out.write(source.substring(start, open));
    out.write("new RegExp(${bind(pattern.toString())},'$flags')");
    start = cursor;
  }
  if (start == 0) return source;
  return (out..write(source.substring(start))).toString();
}

final _tokens = RegExp(
  r'''//[^\r\n]*|/\*[\s\S]*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\x60(?:\\.|[^\x60\\])*\x60|(\.\s*(?:replace(?:All)?|match(?:All)?|split|search)\s*\(\s*/)''',
);
final _flags = RegExp(r'[dgimsuvy]*');

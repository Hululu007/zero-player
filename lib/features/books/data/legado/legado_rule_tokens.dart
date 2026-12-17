import 'dart:convert';

/// Split rule operators outside selectors, quoted strings and templates.
List<String> splitLegadoRule(String input, String operator) {
  final parts = <String>[];
  final expected = <String>[];
  String? quote;
  var start = 0;
  for (var index = 0; index < input.length; index++) {
    final char = input[index];
    if (char == r'\') {
      index++;
      continue;
    }
    if (quote != null) {
      if (char == quote) quote = null;
      continue;
    }
    if (char == "'" || char == '"') {
      quote = char;
    } else if (expected.isEmpty && input.startsWith(operator, index)) {
      parts.add(input.substring(start, index).trim());
      index += operator.length - 1;
      start = index + 1;
    } else if (const {'[', '(', '{'}.contains(char)) {
      expected.add(const {'[': ']', '(': ')', '{': '}'}[char]!);
    } else if (expected.isNotEmpty && char == expected.last) {
      expected.removeLast();
    }
  }
  return [...parts, input.substring(start).trim()];
}

final legadoScriptMarker = RegExp(r'<js>|@js:', caseSensitive: false);

// A common template is a newline or a separator. Decode just literal
// expressions here, leaving calls and other JS operators to the sandbox.
final _stringLiteral = RegExp(
  r"""(?:'(?:[^'\\\r\n]|\\.)*'|"(?:[^"\\\r\n]|\\.)*")\s*""",
);

String? legadoStringLiteral(String expression) {
  var start = 0;
  final output = StringBuffer();
  while (start < expression.length) {
    final part = _stringLiteral.matchAsPrefix(expression, start);
    if (part == null) return null;
    final text = part[0]!.trimRight();
    final buffer = StringBuffer('"');
    for (var i = 1; i < text.length - 1; i++) {
      if (text[i] == r'\') {
        final escaped = text[++i];
        if (escaped != "'") buffer.write(r'\');
        buffer.write(escaped);
      } else {
        if (text[i] == '"') buffer.write(r'\');
        buffer.write(text[i]);
      }
    }
    try {
      output.write(jsonDecode((buffer..write('"')).toString()));
    } on FormatException {
      return null;
    }
    if (part.end == expression.length) return output.toString();
    final plus = RegExp(r'\+\s*').matchAsPrefix(expression, part.end);
    if (plus == null) return null;
    start = plus.end;
  }
  return null;
}

import 'dart:convert';

import 'legado_request.dart';

final legadoFilterPattern = RegExp(r'/(?:\\.|[^/\\])*/[ims]*');
final _filterPatternStart = RegExp(r'=~\s*');

/// Split rule operators outside selectors, quoted strings and templates.
List<String> splitLegadoRule(String input, String operator) {
  // In ## rules a space is a valid pattern or replacement in its own right.
  String part(String text) => operator == '##' ? text : text.trim();
  final parts = <String>[];
  final expected = <String>[];
  String? quote;
  var inClass = false;
  var start = 0;
  for (var index = 0; index < input.length; index++) {
    final char = input[index];
    if (char == r'\') {
      index++;
      continue;
    }
    // After the first ## quotes are literal regex/replacement characters.
    // In particular [^"] and a single HTML quote must not hide the next ##.
    // Keep bracket classes and embedded templates intact.
    if (operator == '##' &&
        parts.isNotEmpty &&
        expected.isEmpty &&
        !input.startsWith('{{', index)) {
      if (inClass) {
        if (char == ']') inClass = false;
      } else if (parts.length == 1 && char == '[') {
        inClass = true;
      } else if (input.startsWith('##', index)) {
        parts.add(input.substring(start, index));
        start = ++index + 1;
      }
      continue;
    }
    if (quote != null) {
      if (char == quote) quote = null;
      continue;
    }
    // A slash-delimited JSON predicate can contain quotes or brackets,
    // even if its pattern is invalid and the next || branch must be used.
    if (char == '=' && expected.isNotEmpty && input.contains('[?')) {
      final prefix = _filterPatternStart.matchAsPrefix(input, index);
      if (prefix != null) {
        final re = legadoFilterPattern.matchAsPrefix(input, prefix.end);
        if (re != null) {
          index = re.end - 1;
          continue;
        }
      }
    }
    if (char == "'" || char == '"') {
      quote = char;
    } else if (expected.isEmpty && input.startsWith(operator, index)) {
      parts.add(part(input.substring(start, index)));
      index += operator.length - 1;
      start = index + 1;
    } else if (const {'[', '(', '{'}.contains(char)) {
      expected.add(const {'[': ']', '(': ')', '{': '}'}[char]!);
    } else if (expected.isNotEmpty && char == expected.last) {
      expected.removeLast();
    }
  }
  return [...parts, part(input.substring(start))];
}

// Direct downloads and refreshes can enter a catalogue without opening the
// detail page first. Only those rules that supply catalogue state need replay.
bool legadoNeedsInfo(Map<String, String> rules, Map<String, String> variables) {
  final writes = RegExp(
    r'@put:|\.\s*(?:put|putMemory|putFile|putVariable|setVariable|putCustomVariable|upCustomIntro|setCustomIntro)\s*\(',
    caseSensitive: false,
  );
  final readsBook = RegExp(
    r'\bbook\s*\.|@get:\{bookName\}|\bget\s*\(\s*["\x27]bookName',
  );
  for (final entry in rules.entries) {
    if (entry.key.startsWith('info') && entry.key != 'infoInit') {
      if (writes.hasMatch(entry.value) ||
          (!variables.containsKey('book.reverseToc') &&
              RegExp(
                r'\bbook\s*\.\s*setReverseToc\s*\(',
              ).hasMatch(entry.value))) {
        return true;
      }
    } else if ((entry.key == 'toc' ||
            entry.key == 'preUpdateJs' ||
            entry.key.startsWith('chapter') ||
            entry.key == 'nextToc') &&
        readsBook.hasMatch(entry.value)) {
      return true;
    }
  }
  return false;
}

final legadoScriptMarker = RegExp(r'<js>|@js:', caseSensitive: false);

// @webjs: is a field extraction mode. It is never a URL script.
final legadoFieldMarker = RegExp(r'<js>|@(?:web)?js:', caseSensitive: false);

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

final legadoPut = RegExp(
  r"""@put:\s*(\{(?:[^{}"']|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')+\})""",
  caseSensitive: false,
);

// Only @put accepts unquoted selector values. Do not extend the JSON
// grammar used for HTTP options, headers or imported source records.
final _assignment = RegExp(
  r"""^("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[\w.-]+)\s*:\s*(.+)$""",
  dotAll: true,
);
final _bareSelector = RegExp(
  r'^[\w$.-](?:\[(?:\d+|\*)\]|[\w$.@-]|&&|\|\||%%)*$',
);

Map<String, String> legadoPutBindings(String input) {
  const invalid = FormatException('Legado 变量定义无效');
  if (input.length < 2 || !input.startsWith('{') || !input.endsWith('}')) {
    throw invalid;
  }
  // Retain commented and quoted JSON accepted by earlier imports.
  if (input.contains('//') || input.contains('/*') || input.contains('\n#')) {
    try {
      final values = decodeLegadoJson(input);
      if (values is Map &&
          values.length <= 32 &&
          values.isNotEmpty &&
          values.keys.every(
            (key) => key is String && key.isNotEmpty && key.length <= 128,
          ) &&
          values.values.every((value) => value is String)) {
        return Map<String, String>.from(values);
      }
    } on FormatException {
      // A quoted selector can itself contain XPath or a regular expression.
    }
  }
  final fields = splitLegadoRule(input.substring(1, input.length - 1), ',');
  final entries = <String>[];
  for (final field in fields) {
    // Some exports omit a comma after a complete quoted selector. Only a
    // newline followed by a new assignment can separate those entries.
    final lines = field.split(RegExp(r"""(?<=["'])\s*\n\s*(?=[\w.-]+\s*:)"""));
    entries.addAll(lines);
    if (entries.length > 33) throw invalid;
  }
  if (entries.last.isEmpty) entries.removeLast();
  if (entries.isEmpty || entries.length > 32) throw invalid;
  final result = <String, String>{};
  for (final entry in entries) {
    final pair = _assignment.firstMatch(entry);
    if (pair == null) throw invalid;
    String decode(String value) {
      if (value.startsWith('"') || value.startsWith("'")) {
        final literal = _stringLiteral.matchAsPrefix(value);
        if (literal?.end != value.length) throw invalid;
        final decoded = legadoStringLiteral(value);
        if (decoded != null) return decoded;
        // Some exports keep a regex escape such as \d in single quotes.
        if (value.startsWith("'")) {
          return value.substring(1, value.length - 1).replaceAll(r"\'", "'");
        }
        throw invalid;
      }
      return value;
    }

    final name = decode(pair[1]!);
    final selector = pair[2]!.trim();
    if (name.isEmpty ||
        name.length > 128 ||
        (!selector.startsWith('"') &&
            !selector.startsWith("'") &&
            (!_bareSelector.hasMatch(selector) ||
                const {'true', 'false', 'null'}.contains(selector) ||
                num.tryParse(selector) != null))) {
      throw invalid;
    }
    result[name] = decode(selector);
  }
  return result;
}

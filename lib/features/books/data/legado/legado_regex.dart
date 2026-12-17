// Dart treats an unknown \h as the literal letter h. Android patterns
// commonly use it inside and outside bracket classes in title cleanup.
String legadoCharacterClasses(String pattern) {
  if (!pattern.contains(r'\h') &&
      !pattern.contains(r'\H') &&
      !pattern.contains(r'\R')) {
    return pattern;
  }
  const horizontal = r'\t \u00a0\u1680\u180e\u2000-\u200a\u202f\u205f\u3000';
  var inClass = false;
  final out = StringBuffer();
  for (var i = 0; i < pattern.length; i++) {
    final c = pattern[i];
    if (c == r'\' && i + 1 < pattern.length) {
      final escaped = pattern[++i];
      out.write(switch (escaped) {
        'h' => inClass ? horizontal : '[$horizontal]',
        'H' when !inClass => '[^$horizontal]',
        'R' when !inClass => r'(?:\r\n|[\n\v\f\r\u0085\u2028\u2029])',
        _ => '\\$escaped',
      });
    } else {
      if (c == '[') inClass = true;
      if (c == ']') inClass = false;
      out.write(c);
    }
  }
  return out.toString();
}

RegExp legadoRegex(String expression, {bool whole = false}) {
  final flags = RegExp(r'^\(\?([ims]+)\)').firstMatch(expression);
  final enabled = flags?[1] ?? '';
  final body = flags == null ? expression : expression.substring(flags.end);
  final normalized = legadoCharacterClasses(body);
  final unicode = normalized.contains(r'\p{') || normalized.contains(r'\P{');
  // An unmatched [ must not be closed by the ] in the full-match suffix.
  if (whole && normalized.contains('[')) {
    RegExp(normalized, unicode: unicode);
  }
  return RegExp(
    whole
        ? '(?:$normalized)'
              r'(?![\s\S])'
        : normalized,
    unicode: unicode,
    caseSensitive: !enabled.contains('i'),
    multiLine: enabled.contains('m'),
    dotAll: enabled.contains('s'),
  );
}

// Android's Pattern always uses Unicode character classes. Only apply these
// translations to source field cleanup, never to URL or access policy tests.
const _word = r'\p{Alphabetic}\p{M}\p{Nd}\p{Pc}\p{Join_Control}';
const _boundary = '(?:(?<=[$_word])(?![$_word])|(?<![$_word])(?=[$_word]))';
const _inside = '(?:(?<=[$_word])(?=[$_word])|(?<![$_word])(?![$_word]))';
final _reference = RegExp(r'[1-9]\d*');
final _namedCapture = RegExp(r'\?<[\w]');
final _range = RegExp(r'\{\d+(?:,\d*)?\}');
final _flag = RegExp(r'\(\?([imsuU]*)(?:-([imsuU]+))?\)');
final _escape = RegExp(r'\\(.)', dotAll: true);
final _simple = RegExp(r'[A-Za-z0-9\\^$.*+?(){}\[\]|/]');

String _escaped(String letter, {required bool inClass}) => switch (letter) {
  'd' => r'\p{Nd}',
  'D' => r'\P{Nd}',
  's' => r'\p{White_Space}',
  'S' => r'\P{White_Space}',
  'w' => inClass ? _word : '[$_word]',
  'W' when !inClass => '[^$_word]',
  'b' when !inClass => _boundary,
  'B' when !inClass => _inside,
  '-' when inClass => r'\-',
  _ => _simple.hasMatch(letter) ? '\\$letter' : letter,
};

String _bracket(String raw) {
  if (raw == r'[\w\W]' || raw == r'[\W\w]') return r'[\s\S]';
  if (raw == r'[\W]') return '[^$_word]';
  if (raw == r'[^\W]') return '[$_word]';
  if (!raw.contains(r'\')) return raw;
  return raw.replaceAllMapped(_escape, (m) => _escaped(m[1]!, inClass: true));
}

/// Translate Java inline switches into scoped regexp modifiers. A switch
/// affects subsequent alternatives but never changes earlier alternatives or
/// the enclosing group. Keep original group numbers for backreferences.
RegExp legadoReplacementPattern(String pattern) {
  final out = StringBuffer();
  final stack = <List<String>>[];
  var flags = <String>[];
  var captures = 0, priorCaptures = 0;
  var at = 0;
  void close() {
    for (var i = 0; i < flags.length; i++) {
      out.write(')');
    }
  }

  void atom(String value) {
    // A possessive quantifier on one character must not give a character
    // back. No extra captures are introduced in this transformation.
    if (at + 1 < pattern.length &&
        pattern[at + 1] == '+' &&
        const {'+', '*', '?'}.contains(pattern[at])) {
      final count = pattern[at];
      at += 2;
      out.write(
        count == '?' ? '(?:$value|(?!$value))' : '$value$count(?!$value)',
      );
    } else {
      out.write(value);
    }
  }

  while (at < pattern.length) {
    if (out.length > 512 * 1024) throw const FormatException('替换表达式过长');
    final char = pattern[at++];
    if (char == r'\' && at < pattern.length) {
      final next = pattern[at++];
      final ref = priorCaptures == 0
          ? null
          : _reference.matchAsPrefix(pattern, at - 1);
      if (ref != null &&
          (int.tryParse(ref[0]!) ?? captures + 1) <= priorCaptures) {
        // A capture from a different top-level alternative cannot participate.
        // Java fails such a backreference. ECMAScript accepts the empty string,
        // which would silently delete ordinary punctuation in chapter rules.
        at = ref.end;
        atom('[]');
      } else if (next == 'Q') {
        final end = pattern.indexOf(r'\E', at);
        out.write(RegExp.escape(pattern.substring(at, end < 0 ? null : end)));
        at = end < 0 ? pattern.length : end + 2;
      } else if ((next == 'p' || next == 'P' || next == 'u') &&
          at < pattern.length &&
          pattern[at] == '{') {
        final end = pattern.indexOf('}', at);
        if (end < 0) throw const FormatException('字符类别未闭合');
        final value = pattern.substring(at - 2, end + 1);
        at = end + 1;
        atom(value);
      } else {
        atom(_escaped(next, inClass: false));
      }
    } else if (char == '[') {
      final start = at - 1;
      // Java allows ] at the start of a nonempty character class. If no
      // closing bracket follows, AnalyzeRule falls back to literal text.
      if (pattern.startsWith(']', at)) {
        if (pattern.indexOf(']', at + 1) < 0) {
          return RegExp(RegExp.escape(pattern), unicode: true);
        }
        at++;
      }
      while (at < pattern.length) {
        final item = pattern[at++];
        if (item == ']') break;
        if (item == r'\' && at < pattern.length) at++;
      }
      final raw = pattern.substring(start, at);
      atom(
        _bracket(raw.startsWith('[]') ? raw.replaceFirst('[]', r'[\]') : raw),
      );
    } else if (char == '(') {
      final m = _flag.matchAsPrefix(pattern, at - 1);
      if (m != null && (m[1]!.isNotEmpty || m[2] != null)) {
        final enable = m[1]!.replaceAll(RegExp('[uU]'), '');
        final disable = (m[2] ?? '').replaceAll(RegExp('[uU]'), '');
        at = m.end;
        if (enable.isEmpty && disable.isEmpty) continue;
        if (flags.length >= 32) throw const FormatException('替换表达式的标志过多');
        final prefix = '(?$enable${disable.isEmpty ? "" : "-$disable"}:';
        out.write(prefix);
        flags.add(prefix);
      } else {
        if (!pattern.startsWith('?', at) ||
            _namedCapture.matchAsPrefix(pattern, at) != null) {
          captures++;
        }
        stack.add(flags);
        flags = [];
        out.write(char);
      }
    } else if (char == ')') {
      close();
      if (stack.isEmpty) throw const FormatException('替换表达式括号不匹配');
      flags = stack.removeLast();
      out.write(char);
    } else if (char == '|' || (char == '^' && flags.isNotEmpty)) {
      // Keep ^ under its multiline flag, then re-enter the modifiers.
      // Dart can otherwise drop case folding after a later branch's anchor.
      if (char == '^') out.write(char);
      close();
      if (char == '|') {
        if (stack.isEmpty) priorCaptures = captures;
        out.write(char);
      }
      for (final flag in flags) {
        out.write(flag);
      }
    } else if (char == '{') {
      final range = _range.matchAsPrefix(pattern, at - 1);
      if (range == null) {
        out.write(r'\{');
      } else {
        out.write(range[0]);
        at = range.end;
      }
    } else if (char == ']' || char == '}') {
      // A trailing ] is a literal in Java but an error in Unicode mode.
      atom('\\$char');
    } else if (r'^$*+?'.contains(char)) {
      out.write(char);
    } else {
      atom(char);
    }
  }
  if (stack.isNotEmpty) throw const FormatException('替换表达式括号未闭合');
  close();
  return RegExp(out.toString(), unicode: true);
}

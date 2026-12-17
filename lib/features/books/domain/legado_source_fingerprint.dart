import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'legado_source.dart';

// Historical quarantine and site repairs identify the original request
// schema. Newly parsed metadata must not let an old rule evade a match.
// Activation/review always compares the full current source instead.
String legadoSourceFingerprint(LegadoSource source) {
  final legacy = source.toJson()
    ..remove('chapterFields')
    ..remove('concurrentRate')
    ..remove('enabledCookieJar')
    ..remove('requiresLogin')
    ..remove('loginPage')
    ..remove('usesBrowser')
    ..remove('headerScript')
    ..remove('skippedHeader');
  if (source.rules.containsKey('subContent')) {
    legacy['rules'] = Map.of(source.rules)..remove('subContent');
  }
  return sha256.convert(utf8.encode(jsonEncode(_canonical(legacy)))).toString();
}

Object? _canonical(Object? value) {
  if (value is Map) {
    final keys = value.keys.cast<String>().toList()..sort();
    return {for (final key in keys) key: _canonical(value[key])};
  }
  if (value is List) return value.map(_canonical).toList();
  return value;
}

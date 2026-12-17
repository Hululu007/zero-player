import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../domain/book.dart';
import '../book_download_evidence.dart';

/// One repository (or one explicitly reviewed probe). Replacing a rule or
/// revoking access must not make the previous state available to a new rule.
final class LegadoMemory {
  final _sources = <String, LegadoSourceMemory>{};
  (int, int)? _generation;

  LegadoSourceMemory forSource(BookSource source, (int, int) generation) {
    if (_generation != generation) {
      _sources.clear();
      _generation = generation;
    }
    final key = bookDownloadSourceFingerprint(source);
    final state = _sources.remove(key) ?? LegadoSourceMemory();
    if (_sources.length >= 64) _sources.remove(_sources.keys.first);
    return _sources[key] = state;
  }
}

final class LegadoSourceMemory {
  String value = '';
  final _queries = <String, _Query>{};

  // A refresh replaces the whole cursor. A late response from a previous
  // search for the same words can then update only its detached cursor.
  LegadoCursor begin(String query, int page) {
    final now = DateTime.now();
    _queries.removeWhere((_, item) => !item.expires.isAfter(now));
    final key = sha256.convert(utf8.encode(query)).toString();
    final older = _queries.remove(key);
    final current = page <= 1 || older == null ? _Query() : older;
    if (_queries.length >= 8) _queries.remove(_queries.keys.first);
    _queries[key] = current;
    current.expires = now.add(const Duration(minutes: 10));
    return LegadoCursor._(current, page);
  }
}

final class _Query {
  late DateTime expires;
  int page = 0;
  Map<String, String> variables = const {};
}

final class LegadoCursor {
  LegadoCursor._(this._query, this.page)
    : variables = page == _query.page + 1 ? Map.of(_query.variables) : {};
  final _Query _query;
  final int page;
  final Map<String, String> variables;

  void commit() {
    if (page <= _query.page) return;
    _query.page = page;
    _query.variables = Map.unmodifiable(variables);
  }
}

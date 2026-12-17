import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../domain/book.dart';
import '../../domain/legado_source.dart';
import '../book_download_evidence.dart';
import 'legado_cache.dart';
import 'legado_cookies.dart';

/// One repository (or one explicitly reviewed probe). Replacing a rule or
/// revoking access must not make the previous state available to a new rule.
final class LegadoMemory {
  LegadoMemory({this.storage});
  final LegadoCacheStorage Function(BookSource)? storage;
  final _sources = <String, LegadoSourceMemory>{};
  (int, int)? _generation;

  void clearCookies() {
    for (final state in _sources.values) {
      state._cookies?.clear();
      state._cookies = null;
    }
  }

  void clear() {
    clearCookies();
    _sources.clear();
  }

  LegadoSourceMemory forSource(BookSource source, (int, int) generation) {
    if (_generation != generation) {
      clear();
      _generation = generation;
    }
    final key = bookDownloadSourceFingerprint(source);
    final state =
        _sources.remove(key) ??
        LegadoSourceMemory(
          source.legado?.usesBookState == true ||
                  source.legado?.usesCache == true ||
                  source.legado?.usesExploreChoices == true
              ? storage?.call(source)
              : null,
        );
    if (_sources.length >= 64) _sources.remove(_sources.keys.first);
    return _sources[key] = state;
  }
}

final class LegadoSourceMemory {
  LegadoSourceMemory([LegadoCacheStorage? storage])
    : cache = LegadoCache(storage);
  final LegadoCache cache;
  LegadoCookieJar? _cookies;
  LegadoCookieJar cookies(Uri site) => _cookies ??= LegadoCookieJar(site);
  List<LegadoExploreChoice> choices = const [];
  int choiceRevision = 0;

  Future<void> choose(String title, String value, void Function() check) async {
    final revision = choiceRevision;
    void current() {
      check();
      if (revision != choiceRevision ||
          !choices.any((c) => c.title == title && c.values.contains(value))) {
        throw const FormatException('筛选条件已变化，请刷新后重试');
      }
    }

    current();
    final frame = await cache.begin();
    current();
    frame.saveChoices({title: value});
    await cache.commit(frame, current);
    current();
    choices = const [];
    choiceRevision++;
  }

  String value = '';
  final _queries = <String, _Query>{};
  final _directories = <String, Uri>{};
  final _locations = <String, Uri>{};
  Uri? location(Book book) => _locations[book.id];

  // A relocated book keeps its shelf ID. Expose only its public same-site
  // path to chapter rules, scoped to this source and permission generation.
  void rememberLocation(Book book, Book? located) {
    _locations.remove(book.id);
    if (located == null || located.request.isNotEmpty) return;
    final uri = located.uri;
    if (uri.scheme != 'https' ||
        uri.origin != book.uri.origin ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty ||
        uri.path.length > 2048) {
      return;
    }
    if (_locations.length >= 32) _locations.remove(_locations.keys.first);
    _locations[book.id] = uri;
  }

  final _next = <String, Map<String, Uri>>{};

  // Store only reviewed public paths, never a request body or a signed URL.
  // Rebuilding from the visible catalogue also covers a saved shelf on restart.
  void directory(Book book, Uri address) {
    _directories.remove(book.id);
    if (_directories.length >= 32) _directories.remove(_directories.keys.first);
    if (address.scheme == 'https' &&
        address.origin == book.uri.origin &&
        !address.hasQuery &&
        !address.hasFragment &&
        address.userInfo.isEmpty) {
      _directories[book.id] = address;
    }
  }

  void visible(Book book, List<BookChapter> chapters) {
    _next.remove(book.id);
    if (_next.length >= 4) _next.remove(_next.keys.first);
    final paths = <String, Uri>{};
    var length = 0;
    if (chapters.length < 2) return;
    for (var i = 0; i < chapters.length; ++i) {
      final previous = chapters[i];
      // Only expose a wrap to the actual first visible chapter. A hidden
      // boundary cannot be replaced with a different address after filtering.
      final next = i + 1 < chapters.length ? chapters[i + 1] : chapters.first;
      final uri = next.uri;
      if (previous.nextChapterId != next.id ||
          next.request.isNotEmpty ||
          uri.hasQuery ||
          uri.hasFragment ||
          uri.userInfo.isNotEmpty ||
          uri.scheme != 'https' ||
          uri.origin != book.uri.origin) {
        continue;
      }
      length += uri.path.length + previous.id.length;
      if (length > 512 * 1024) break;
      paths[previous.id] = uri;
    }
    if (paths.isNotEmpty) _next[book.id] = paths;
  }

  ({Uri? toc, Uri? next}) navigation(Book book, BookChapter chapter) {
    final next = _next[book.id]?[chapter.id];
    return (
      toc: _directories[book.id],
      next: next != null && BookChapter('', next).id == chapter.nextChapterId
          ? next
          : null,
    );
  }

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

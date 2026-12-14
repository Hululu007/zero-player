import 'dart:convert';

import 'book.dart';
import 'book_text_version.dart';

/// The chapter links chosen for one configured whole-book translation.
final class BookTranslationDependencies {
  const BookTranslationDependencies._(this.chapters);

  factory BookTranslationDependencies(Map<String, Iterable<String>> links) {
    if (links.isEmpty) return empty;
    if (links.length >= bookChapterCatalogLimit) throw _invalid;
    return BookTranslationDependencies._(
      Map.unmodifiable({
        for (final id in links.keys.toList()..sort())
          _chapterId(id): _sources(links[id]!, id),
      }),
    );
  }

  static const empty = BookTranslationDependencies._({});
  static const _invalid = FormatException('前章摘要关联无效');
  static final _digest = RegExp(r'^[0-9a-f]{64}$');
  final Map<String, List<String>> chapters;
  bool get isEmpty => chapters.isEmpty;

  String get identity => versionTextDigest(jsonEncode(toJson()));
  Map<String, Object> toJson() => {'version': 1, 'chapters': chapters};

  static BookTranslationDependencies decode(Object? value) {
    if (value == null) return empty;
    if (value case {
      'version': 1,
      'chapters': final Map links,
    } when links.length < bookChapterCatalogLimit) {
      final result = <String, List<String>>{};
      for (final entry in links.entries) {
        if (entry.key is! String || entry.value is! List) throw _invalid;
        final sources = entry.value as List;
        if (sources.length >= bookChapterCatalogLimit ||
            sources.any((source) => source is! String)) {
          throw _invalid;
        }
        result[entry.key as String] = sources.cast<String>();
      }
      return BookTranslationDependencies(result);
    }
    throw _invalid;
  }

  static String _chapterId(String id) {
    if (!_digest.hasMatch(id)) throw _invalid;
    return id;
  }

  static List<String> _sources(Iterable<String> ids, String target) {
    final sorted = ids.map(_chapterId).toList()..sort();
    if (sorted.isEmpty ||
        sorted.length >= bookChapterCatalogLimit ||
        sorted.contains(target) ||
        sorted.toSet().length != sorted.length) {
      throw _invalid;
    }
    return List.unmodifiable(sorted);
  }
}

part of 'book_work_archive.dart';

typedef ArchivedChapterTranslation = ({
  String chapter,
  String source,
  String payload,
  bool hasRevisions,
  bool hasOrigins,
});

List<ArchivedChapterTranslation> _decodeArchivedTranslations(
  Object? raw,
  Iterable<ArchivedWorkBranch> branches,
) {
  if (raw == null) return const [];
  if (raw is! List || raw.isEmpty || raw.length > 100000) {
    throw _invalidTranslations;
  }
  final catalogs = Set<List<ArchivedWorkChapter>>.identity();
  final chapters = {
    for (final branch in branches)
      if (catalogs.add(branch.chapters))
        for (final item in branch.chapters) item.id,
  };
  final seen = <(String, String)>{};
  final translations = <ArchivedChapterTranslation>[];
  for (final row in raw) {
    if (row
        case [
              final String chapter,
              final String source,
              final String payload,
            ] ||
            [
              final String chapter,
              final String source,
              final String payload,
              true,
            ] ||
            [
              final String chapter,
              final String source,
              final String payload,
              bool _,
              true,
            ]
        when chapters.contains(chapter) &&
            BookWorkArchive.hash.hasMatch(source) &&
            BookWorkArchive.hash.hasMatch(payload) &&
            seen.add((chapter, source))) {
      translations.add((
        chapter: chapter,
        source: source,
        payload: payload,
        hasRevisions: row.length >= 4 && row[3] == true,
        hasOrigins: row.length == 5,
      ));
    } else {
      throw _invalidTranslations;
    }
  }
  return List.unmodifiable(translations);
}

const _invalidTranslations = FormatException('作品包中的已采用译文清单无效');

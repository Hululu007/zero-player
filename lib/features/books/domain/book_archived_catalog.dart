part of 'book_work_archive.dart';

Map<String, Object> _encodeMissingOriginals(Map<String, Set<String>> missing) {
  final catalogIds = Map<Set<String>, int>.identity();
  final catalogs = <List<String>>[];
  final versions = {
    for (final revision in missing.keys.toList()..sort())
      revision: catalogIds.putIfAbsent(missing[revision]!, () {
        catalogs.add(missing[revision]!.toList()..sort());
        return catalogs.length - 1;
      }),
  };
  return {'catalogs': catalogs, 'versions': versions};
}

Map<String, Set<String>> _decodeMissingOriginals(
  Object? raw,
  Iterable<ArchivedWorkBranch> branches,
) {
  if (raw == null) return const {};
  if (raw case {
    'catalogs': final List catalogs,
    'versions': final Map versions,
  } when catalogs.isNotEmpty && versions.isNotEmpty) {
    final lists = catalogs.map(_missingChapterIds).toList(growable: false);
    final missing = <String, Set<String>>{};
    final used = <int>{};
    for (final revision in versions.entries) {
      if (revision case MapEntry(key: final String id, value: final int index)
          when BookWorkArchive.hash.hasMatch(id) &&
              index >= 0 &&
              index < lists.length) {
        missing[id] = lists[index];
        used.add(index);
      } else {
        throw _invalidMissingOriginals;
      }
    }
    if (used.length != lists.length) throw _invalidMissingOriginals;
    _requireMissingChapterMembership(branches, missing);
    return Map.unmodifiable(missing);
  }
  throw _invalidMissingOriginals;
}

Set<String> _missingChapterIds(Object? raw) {
  if (raw is! List || raw.isEmpty || raw.length > bookChapterCatalogLimit) {
    throw _invalidMissingOriginals;
  }
  final values = <String>{};
  for (final item in raw) {
    if (item is! String ||
        !BookWorkArchive.hash.hasMatch(item) ||
        !values.add(item)) {
      throw _invalidMissingOriginals;
    }
  }
  return Set.unmodifiable(values);
}

void _requireMissingChapterMembership(
  Iterable<ArchivedWorkBranch> branches,
  Map<String, Set<String>> missing,
) {
  final found = <String>{};
  final validated = Map<List<ArchivedWorkChapter>, Set<Set<String>>>.identity();
  for (final branch in branches) {
    Set<String>? chapters;
    for (final change in branch.history) {
      final absence = missing[change.id];
      if (absence == null) continue;
      found.add(change.id);
      final checked = validated.putIfAbsent(
        branch.chapters,
        () => Set.identity(),
      );
      if (!checked.add(absence)) continue;
      chapters ??= branch.chapters.map((item) => item.id).toSet();
      if (!absence.every(chapters.contains)) throw _invalidMissingOriginals;
    }
  }
  if (found.length != missing.length) throw _invalidMissingOriginals;
}

const _invalidMissingOriginals = FormatException('作品包中的版本缺章记录无效');

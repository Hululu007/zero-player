part of 'book_store.dart';

extension BookStoreArchiveReading on BookStore {
  Future<List<ArchivedEditionReading>> collectArchiveReading(
    Book book,
    Iterable<ArchivedWorkBranch> branches, {
    ({
      Map<String, String> branches,
      Future<List<String>> Function(String branch, String revision) chapterIds,
    })?
    live,
    required void Function() check,
    required void Function(String) requireText,
  }) async {
    check();
    if (await isPrivateBook(book.id)) {
      throw const FormatException('私密作品不能保存到普通作品包');
    }
    final snapshots = await _archiveReadingRows(book);
    check();
    if (snapshots.isEmpty) return const [];
    final collected = <ArchivedEditionReading>[];
    final branchByName = {for (final item in branches) item.name: item};
    for (final branch in branchByName.values) {
      if (snapshots.isEmpty) break;
      Map<String, String>? chapters;
      Map<String, int>? sections;
      List<String>? restoredOrder;
      for (
        var version = live == null ? 0 : 1;
        version <= branch.history.length && snapshots.isNotEmpty;
        version++
      ) {
        check();
        final revision = version == 0 ? null : branch.history[version - 1].id;
        final scope = live == null
            ? restoredWorkReadingScope(book, branch.name, version)
            : liveWorkReadingScope(live.branches[branch.name]!, revision!);
        final snapshot = snapshots.remove(scope);
        if (snapshot == null) continue;
        chapters ??= {
          for (final item in branch.chapters)
            (live == null
                    ? BookWorkArchive.recoveredChapter(book, item).id
                    : item.id):
                item.id,
        };
        final position = _portableReadingRecord(
          snapshot[EditionReadingRecord.position],
          chapters,
        );
        final rawNotes = snapshot[EditionReadingRecord.annotations];
        if (rawNotes != null && rawNotes is! List) {
          throw const FormatException('读者笔记记录无效');
        }
        final notes = <Map<String, Object?>>[];
        for (final note in (rawNotes as List?) ?? const []) {
          final record = _portableReadingRecord(note, chapters);
          if (record == null) continue;
          requireText('${record['note']} ${record['quote']}');
          notes.add(record);
        }
        var marks = ReadingMark.decode(snapshot[EditionReadingRecord.marks]);
        if (marks.isNotEmpty) {
          final order = live == null
              ? (restoredOrder ??= chapters.keys.toList(growable: false))
              : await live.chapterIds(branch.name, revision!);
          check();
          sections ??= {
            for (var index = 0; index < branch.chapters.length; index++)
              branch.chapters[index].id: index,
          };
          marks = _portableReadingMarks(
            marks,
            scope,
            order,
            chapters,
            sections,
            requireText,
          );
        }
        if (position != null || notes.isNotEmpty || marks.isNotEmpty) {
          collected.add(
            ArchivedEditionReading(
              branch: branch.name,
              version: version,
              position: position,
              notes: notes,
              marks: marks,
            ),
          );
        }
      }
    }
    return collected.isEmpty
        ? const []
        : ArchivedEditionReading.decode([
            for (final item in collected) item.toJson(),
          ], branchByName);
  }

  Future<Map<String, Map<EditionReadingRecord, Object?>>> _archiveReadingRows(
    Book book,
  ) async {
    final prefix = 'books_variants:${book.id}:reading:';
    final rows = await db.rows(
      "SELECT key, value FROM app_meta WHERE key GLOB ? AND "
      "(key GLOB '*:position' OR key GLOB '*:annotations' OR key GLOB '*:marks')",
      ['$prefix*'],
    );
    final records = <String, Map<EditionReadingRecord, Object?>>{};
    for (final row in rows) {
      final key = (row['key'] as String).substring(prefix.length).split(':');
      if (key.length != 2 || !_editionScopePattern.hasMatch(key.first)) {
        continue;
      }
      final record = EditionReadingRecord.values.byName(key.last);
      (records[key.first] ??= {})[record] = jsonDecode(row['value'] as String);
    }
    return records;
  }

  Future<void> restoreArchiveReading(
    Book book,
    BookWorkArchive work,
    void Function() check,
  ) async {
    if (work.reading.isEmpty) return;
    final branches = {for (final branch in work.branches) branch.name: branch};
    final chapterByCatalog =
        Map<List<ArchivedWorkChapter>, Map<String, BookChapter>>.identity();
    for (final snapshot in work.reading) {
      check();
      final catalog = branches[snapshot.branch]!.chapters;
      final chapters = chapterByCatalog.putIfAbsent(
        catalog,
        () => {
          for (final item in catalog)
            item.id: BookWorkArchive.recoveredChapter(book, item),
        },
      );
      final scope = restoredWorkReadingScope(
        book,
        snapshot.branch,
        snapshot.version,
      );
      if (snapshot.position case final position?) {
        await writeBookValue(
          book,
          editionReadingKey(book, scope, EditionReadingRecord.position),
          {...position, 'chapter': chapters[position['chapter']]!.id},
        );
      }
      if (snapshot.notes.isNotEmpty) {
        await writeBookValue(
          book,
          editionReadingKey(book, scope, EditionReadingRecord.annotations),
          [
            for (final note in snapshot.notes)
              {
                ...note,
                'chapter': chapters[note['chapter']]!.id,
                'title': chapters[note['chapter']]!.title,
              },
          ],
        );
      }
      if (snapshot.marks.isNotEmpty) {
        await writeBookValue(
          book,
          editionReadingKey(book, scope, EditionReadingRecord.marks),
          [for (final mark in snapshot.marks) mark.toJson()],
        );
      }
    }
  }
}

List<ReadingMark> _portableReadingMarks(
  List<ReadingMark> marks,
  String scope,
  List<String> order,
  Map<String, String> chapters,
  Map<String, int> sections,
  void Function(String) requireText,
) {
  final portable = <ReadingMark>[];
  for (final mark in marks) {
    if (mark.section >= order.length) continue;
    final chapter = order[mark.section];
    final section = sections[chapters[chapter]];
    if (section == null) continue;
    requireText(mark.quote);
    portable.add(
      mark.copyWith(
        section: section,
        editionOrigin: mark.editionOrigin ?? (scope: scope, chapter: chapter),
      ),
    );
  }
  return portable;
}

Map<String, Object?>? _portableReadingRecord(
  Object? raw,
  Map<String, String> chapters,
) {
  if (raw == null) return null;
  if (raw is! Map || raw['chapter'] is! String) {
    throw const FormatException('版本阅读位置无效');
  }
  final chapter = chapters[raw['chapter']];
  if (chapter == null) return null;
  return {...Map<String, Object?>.from(raw), 'chapter': chapter};
}

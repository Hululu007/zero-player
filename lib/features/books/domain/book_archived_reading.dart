part of 'book_work_archive.dart';

String liveWorkReadingScope(String branch, String revision) =>
    versionTextDigest(jsonEncode(['work', branch, revision]));

String restoredWorkReadingScope(Book book, String branch, int version) =>
    versionTextDigest(jsonEncode(['archive', book.id, branch, version]));

final class ArchivedEditionReading {
  const ArchivedEditionReading({
    required this.branch,
    required this.version,
    required this.position,
    required this.notes,
    this.marks = const [],
  });

  final String branch;
  final int version;
  final Map<String, Object?>? position;
  final List<Map<String, Object?>> notes;
  final List<ReadingMark> marks;

  List<Object?> toJson() => [
    branch,
    version,
    position,
    notes,
    if (marks.isNotEmpty) [for (final mark in marks) mark.toJson()],
  ];

  static List<ArchivedEditionReading> decode(
    Object? raw,
    Map<String, ArchivedWorkBranch> branches,
  ) {
    if (raw == null) return const [];
    if (raw is! List || raw.isEmpty || raw.length > 20000) throw _invalid;
    final result = <ArchivedEditionReading>[];
    final versions = <(String, int)>{};
    final catalogs = Map<List<ArchivedWorkChapter>, Set<String>>.identity();
    for (final row in raw) {
      if (row case [
        final String name,
        final int version,
        final position,
        final List notes,
        ...final extra,
      ] when version >= 0 && notes.length <= 1000 && extra.length <= 1) {
        final branch = branches[name];
        if (branch == null ||
            version > branch.history.length ||
            !versions.add((name, version))) {
          throw _invalid;
        }
        final chapters = catalogs.putIfAbsent(
          branch.chapters,
          () => branch.chapters.map((item) => item.id).toSet(),
        );
        final marks = extra.isEmpty
            ? const <ReadingMark>[]
            : ReadingMark.decode(extra.single);
        if ((position == null && notes.isEmpty && marks.isEmpty) ||
            (extra.isNotEmpty && marks.isEmpty) ||
            marks.any(
              (mark) =>
                  mark.section >= branch.chapters.length ||
                  mark.editionOrigin == null,
            )) {
          throw _invalid;
        }
        final ids = <String>{};
        result.add(
          ArchivedEditionReading(
            branch: name,
            version: version,
            position: position == null
                ? null
                : _readingLocation(position, 'fraction', chapters),
            notes: List.unmodifiable(
              notes.map((raw) => _readingNote(raw, chapters, ids)),
            ),
            marks: List.unmodifiable(marks),
          ),
        );
      } else {
        throw _invalid;
      }
    }
    return List.unmodifiable(result);
  }

  static Map<String, Object?> _readingLocation(
    Object? raw,
    String field,
    Set<String> chapters,
  ) {
    if (raw is! Map) throw _invalid;
    final chapter = raw['chapter'];
    final fraction = raw[field];
    final offset = raw['offset'];
    if (chapter is! String ||
        !chapters.contains(chapter) ||
        fraction is! num ||
        !fraction.isFinite ||
        fraction < 0 ||
        fraction > 1 ||
        (offset != null &&
            (offset is! int || offset < 0 || offset > 32 * 1024 * 1024))) {
      throw _invalid;
    }
    return {'chapter': chapter, field: fraction.toDouble(), 'offset': ?offset};
  }

  static Map<String, Object?> _readingNote(
    Object? raw,
    Set<String> chapters,
    Set<String> ids,
  ) {
    final location = _readingLocation(raw, 'position', chapters);
    if (raw
        case {
          'id': final String id,
          'note': final String note,
          'quote': final String quote,
        }
        when _noteId.hasMatch(id) &&
            ids.add(id) &&
            note.length <= 32000 &&
            quote.length <= 4000) {
      return {...location, 'id': id, 'note': note, 'quote': quote};
    }
    throw _invalid;
  }

  static final _noteId = RegExp(r'^[a-zA-Z0-9._-]{1,120}$');
  static const _invalid = FormatException('作品包中的版本阅读记录无效');
}

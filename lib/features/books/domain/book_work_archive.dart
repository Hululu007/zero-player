import 'dart:convert';

import 'book.dart';
import 'book_story_entry.dart';
import 'book_text_version.dart';
import 'book_work_stage_checkpoint.dart';
import 'book_work_stage_draft.dart';
import 'reading_mark.dart';

part 'book_archived_reading.dart';
part 'book_archived_catalog.dart';
part 'book_archived_stage_inputs.dart';
part 'book_archived_translations.dart';

typedef ArchivedWorkChapter = ({
  String id,
  String title,
  String origin,
  String text,
});
typedef ArchivedWorkChange = ({
  String id,
  String chapter,
  String chapterRevision,
  String sourceText,
  String original,
  String modified,
  List<BookStoryEntry> notes,
  String? restoredFrom,
});
typedef ArchivedWorkFork = ({String branch, String revision});
typedef ArchivedStageSummary = ({String bodyDigest, String text});
typedef ArchivedWorkBranch = ({
  String name,
  List<ArchivedWorkChapter> chapters,
  List<ArchivedWorkChange> history,
  ArchivedWorkFork? fork,
  bool archived,
});

/// The portable representation of a novel. References identify bytes in
/// the archive and never authorize an HTTP request or a live download.
final class BookWorkArchive {
  static const localTextOrigin = '本地 TXT';

  BookWorkArchive({
    required this.title,
    required this.author,
    required this.origin,
    required this.name,
    required this.chapters,
    required this.history,
    this.fork,
    this.archived = false,
    this.additionalBranches = const [],
    this.reading = const [],
    this.missingOriginals = const {},
    this.translations = const [],
    this.stageSummaries = const {},
    this.stageCheckpoints = const {},
  });

  final String title, author, origin, name;
  final List<ArchivedWorkChapter> chapters;

  /// Oldest first. Each entry adopts a chapter revision into the branch.
  final List<ArchivedWorkChange> history;
  final ArchivedWorkFork? fork;
  final bool archived;
  final List<ArchivedWorkBranch> additionalBranches;
  final List<ArchivedEditionReading> reading;
  final Map<String, Set<String>> missingOriginals;
  final List<ArchivedChapterTranslation> translations;
  final Map<String, ArchivedStageSummary> stageSummaries;
  final Map<String, BookWorkStageCheckpoint> stageCheckpoints;
  late final Map<String, ArchivedWorkChapter> _originals = {
    for (final chapter in chapters.reversed) chapter.text: chapter,
  };

  ArchivedWorkChapter? originalWithDigest(String digest) => _originals[digest];

  static BookChapter recoveredChapter(Book book, ArchivedWorkChapter chapter) =>
      BookChapter(chapter.title, book.uri.replace(fragment: chapter.id));

  Set<String> missingAt(ArchivedWorkBranch branch, int version) => version == 0
      ? const {}
      : missingOriginals[branch.history[version - 1].id] ?? const {};

  String? stageSummaryFor(ArchivedWorkChange edit) {
    final summary = stageSummaries[edit.chapterRevision];
    return summary != null && summary.bodyDigest == edit.modified
        ? summary.text
        : null;
  }

  BookWorkArchive copyWith({
    List<ArchivedEditionReading>? reading,
    Map<String, Set<String>>? missingOriginals,
    List<ArchivedChapterTranslation>? translations,
    Map<String, ArchivedStageSummary>? stageSummaries,
    Map<String, BookWorkStageCheckpoint>? stageCheckpoints,
  }) => BookWorkArchive(
    title: title,
    author: author,
    origin: origin,
    name: name,
    chapters: chapters,
    history: history,
    fork: fork,
    archived: archived,
    additionalBranches: additionalBranches,
    reading: reading ?? this.reading,
    missingOriginals: missingOriginals ?? this.missingOriginals,
    translations: translations ?? this.translations,
    stageSummaries: stageSummaries ?? this.stageSummaries,
    stageCheckpoints: stageCheckpoints ?? this.stageCheckpoints,
  );

  ArchivedWorkBranch get primary => (
    name: name,
    chapters: chapters,
    history: history,
    fork: fork,
    archived: archived,
  );

  Iterable<ArchivedWorkBranch> get branches sync* {
    yield primary;
    yield* additionalBranches;
  }

  static Map<String, ArchivedWorkChange> changesAt(
    ArchivedWorkBranch branch,
    int version, {
    void Function(ArchivedWorkChange, int)? visit,
  }) {
    final history = branch.history;
    if (version < 0 || version > history.length) {
      throw const FormatException('作品包没有这个版本');
    }
    final positions = {
      for (var index = 0; index < version; index++) history[index].id: index,
    };
    final changes = <String, ArchivedWorkChange>{};
    var index = version - 1;
    while (index >= 0) {
      final change = history[index];
      if (change.restoredFrom case final target?) {
        final older = positions[target];
        if (older == null || older >= index) throw _invalid;
        index = older;
      } else {
        visit?.call(change, index + 1);
        changes.putIfAbsent(change.chapter, () => change);
        index--;
      }
    }
    return Map.unmodifiable(changes);
  }

  int get historyCount => {
    for (final branch in branches)
      for (final change in branch.history) change.id,
  }.length;

  Set<String> get textReferences => {
    ...bodyReferences,
    for (final item in translations) item.payload,
  };

  Set<String> get bodyReferences {
    final catalogs = Set<List<ArchivedWorkChapter>>.identity();
    return {
      for (final branch in branches) ...{
        if (catalogs.add(branch.chapters))
          for (final chapter in branch.chapters) chapter.text,
        for (final change in branch.history) ...{
          change.sourceText,
          change.original,
          change.modified,
        },
      },
    };
  }

  Map<String, Object?> toJson() {
    final catalogIds = Map<List<ArchivedWorkChapter>, int>.identity();
    catalogIds[chapters] = 0;
    final extraCatalogs = <List<Object?>>[];
    final extras = [
      for (final branch in additionalBranches)
        [
          branch.name,
          catalogIds.putIfAbsent(branch.chapters, () {
            extraCatalogs.add(_encodeChapters(branch.chapters));
            return extraCatalogs.length;
          }),
          _encodeHistory(branch.history),
          if (branch.fork != null || branch.archived) _encodeFork(branch.fork),
          if (branch.archived) true,
        ],
    ];
    return {
      'title': title,
      'author': author,
      'origin': origin,
      'name': name,
      'chapters': _encodeChapters(chapters),
      'history': _encodeHistory(history),
      if (fork != null) 'fork': _encodeFork(fork),
      if (archived) 'archived': true,
      if (extraCatalogs.isNotEmpty) 'additionalCatalogs': extraCatalogs,
      if (extras.isNotEmpty) 'branches': extras,
      if (reading.isNotEmpty)
        'reading': [for (final record in reading) record.toJson()],
      if (missingOriginals.isNotEmpty)
        'missingOriginals': _encodeMissingOriginals(missingOriginals),
      if (translations.isNotEmpty)
        'translations': [
          for (final item in translations)
            [
              item.chapter,
              item.source,
              item.payload,
              if (item.hasRevisions || item.hasOrigins) item.hasRevisions,
              if (item.hasOrigins) true,
            ],
        ],
      if (stageSummaries.isNotEmpty)
        'stageSummaries': {
          for (final revision in stageSummaries.keys.toList()..sort())
            revision: [
              stageSummaries[revision]!.bodyDigest,
              stageSummaries[revision]!.text,
            ],
        },
      if (stageCheckpoints.isNotEmpty)
        'stageCheckpoints': {
          for (final revision in stageCheckpoints.keys.toList()..sort())
            revision: stageCheckpoints[revision]!.toJson(),
        },
    };
  }

  static List<String>? _encodeFork(ArchivedWorkFork? fork) =>
      fork == null ? null : [fork.branch, fork.revision];

  static List<Object?> _encodeChapters(List<ArchivedWorkChapter> chapters) => [
    for (final item in chapters) [item.id, item.title, item.origin, item.text],
  ];

  static List<Object?> _encodeHistory(List<ArchivedWorkChange> history) => [
    for (final item in history)
      [
        item.id,
        item.chapter,
        item.chapterRevision,
        item.sourceText,
        item.original,
        item.modified,
        [for (final note in item.notes) note.toJson()],
        ?item.restoredFrom,
      ],
  ];

  factory BookWorkArchive.fromJson(Object? value) {
    if (value
        case {
          'title': final String title,
          'author': final String author,
          'origin': final String origin,
          'name': final String name,
          'chapters': final List chapters,
          'history': final List revisions,
        }
        when title.isNotEmpty &&
            title == bookLabel(title) &&
            author == bookLabel(author) &&
            _validName(name) &&
            origin.length <= 253 &&
            revisions.isNotEmpty) {
      _requireDomain(origin);
      final catalog = _chapters(chapters);
      final fields = value as Map;
      final work = BookWorkArchive(
        title: title,
        author: author,
        origin: origin,
        name: name,
        chapters: catalog.chapters,
        history: _history(revisions, catalog.ids),
        fork: _fork(fields['fork']),
        archived: _archived(fields['archived']),
        additionalBranches: _additionalBranches(
          name,
          catalog,
          fields['additionalCatalogs'],
          fields['branches'],
        ),
      );
      _validateForks(work.branches);
      if (fields['reading'] == null &&
          fields['missingOriginals'] == null &&
          fields['translations'] == null &&
          fields['stageSummaries'] == null &&
          fields['stageCheckpoints'] == null) {
        return work;
      }
      final summaries = _decodeStageSummaries(
        fields['stageSummaries'],
        work.branches,
      );
      return work.copyWith(
        reading: ArchivedEditionReading.decode(fields['reading'], {
          for (final branch in work.branches) branch.name: branch,
        }),
        missingOriginals: _decodeMissingOriginals(
          fields['missingOriginals'],
          work.branches,
        ),
        translations: _decodeArchivedTranslations(
          fields['translations'],
          work.branches,
        ),
        stageSummaries: summaries,
        stageCheckpoints: _decodeStageCheckpoints(
          fields['stageCheckpoints'],
          work.branches,
          summaries,
        ),
      );
    }
    throw _invalid;
  }

  static Map<String, ArchivedStageSummary> _decodeStageSummaries(
    Object? raw,
    Iterable<ArchivedWorkBranch> branches,
  ) {
    if (raw == null) return const {};
    if (raw is! Map || raw.isEmpty) throw _invalid;
    final bound = {
      for (final branch in branches)
        for (final change in branch.history)
          if (raw.containsKey(change.chapterRevision))
            (change.chapterRevision, change.modified),
    };
    final summaries = <String, ArchivedStageSummary>{};
    for (final field in raw.entries) {
      if ((field.key, field.value) case (
        final String revision,
        [final String digest, final Object summary],
      ) when bound.contains((revision, digest))) {
        summaries[revision] = (
          bodyDigest: digest,
          text: BookWorkStageDraft.readSummary(summary),
        );
      } else {
        throw _invalid;
      }
    }
    return Map.unmodifiable(summaries);
  }

  static Map<String, BookWorkStageCheckpoint> _decodeStageCheckpoints(
    Object? raw,
    Iterable<ArchivedWorkBranch> branches,
    Map<String, ArchivedStageSummary> summaries,
  ) {
    if (raw == null) return const {};
    if (raw is! Map || raw.isEmpty) throw _invalid;
    final checkpoints = <String, BookWorkStageCheckpoint>{};
    for (final branch in branches) {
      var hasProvenance = false;
      for (final (index, change) in branch.history.indexed) {
        if (!raw.containsKey(change.id)) continue;
        final stage = checkpoints.putIfAbsent(
          change.id,
          () => BookWorkStageCheckpoint.fromJson(raw[change.id]),
        );
        hasProvenance |= stage.inputs != null || stage.links != null;
        final start = index + 1 - stage.members.length;
        if (start < 0) throw _invalid;
        for (final (offset, member) in stage.members.indexed) {
          final source = branch.history[start + offset];
          if (source.restoredFrom != null ||
              source.chapter != member.chapter ||
              source.chapterRevision != member.revision ||
              summaries[member.revision]?.bodyDigest != source.modified) {
            throw _invalid;
          }
        }
      }
      if (hasProvenance) {
        _validateArchivedStageInputs(branch, checkpoints, summaries);
      }
    }
    if (checkpoints.length != raw.length) throw _invalid;
    return Map.unmodifiable(checkpoints);
  }

  static bool _validName(String name) =>
      name.isNotEmpty && name == bookLabel(name, 80);

  static ({List<ArchivedWorkChapter> chapters, Set<String> ids}) _chapters(
    Object? raw,
  ) {
    if (raw is! List || raw.isEmpty || raw.length > bookChapterCatalogLimit) {
      throw _invalid;
    }
    final ids = <String>{};
    final chapters = List<ArchivedWorkChapter>.unmodifiable([
      for (final row in raw) _chapter(row, ids),
    ]);
    return (chapters: chapters, ids: ids);
  }

  static List<ArchivedWorkChange> _history(List raw, Set<String> chapters) {
    if (raw.length > 20000) throw _invalid;
    final earlier = <String, ArchivedWorkChange>{};
    for (final row in raw) {
      final change = _revision(row, chapters);
      if (earlier.containsKey(change.id)) throw _invalid;
      if (change.restoredFrom case final target?) {
        final source = earlier[target];
        if (source == null || !_sameChapterEdit(source, change)) throw _invalid;
      }
      earlier[change.id] = change;
    }
    return List.unmodifiable(earlier.values);
  }

  static List<ArchivedWorkBranch> _additionalBranches(
    String name,
    ({List<ArchivedWorkChapter> chapters, Set<String> ids}) primary,
    Object? rawCatalogs,
    Object? rawBranches,
  ) {
    if (rawBranches == null && rawCatalogs == null) return const [];
    if (rawBranches is! List ||
        rawBranches.isEmpty ||
        rawBranches.length >= 200 ||
        rawCatalogs != null &&
            (rawCatalogs is! List || rawCatalogs.length > rawBranches.length)) {
      throw _invalid;
    }
    final catalogs = [
      primary,
      for (final item in (rawCatalogs as List?) ?? const []) _chapters(item),
    ];
    final unused = {for (var id = 1; id < catalogs.length; id++) id};
    final names = {name};
    final result = <ArchivedWorkBranch>[];
    for (final row in rawBranches) {
      if (row
          case [
            final String branch,
            final int id,
            final List revisions,
            ...final tail,
          ]
          when _validName(branch) &&
              names.add(branch) &&
              id >= 0 &&
              id < catalogs.length &&
              tail.length <= 2) {
        unused.remove(id);
        final catalog = catalogs[id];
        result.add((
          name: branch,
          chapters: catalog.chapters,
          history: _history(revisions, catalog.ids),
          fork: _fork(tail.firstOrNull),
          archived: _archived(tail.length == 2 ? tail.last : null),
        ));
      } else {
        throw _invalid;
      }
    }
    if (unused.isNotEmpty) throw _invalid;
    return List.unmodifiable(result);
  }

  static bool _archived(Object? raw) => switch (raw) {
    null => false,
    true => true,
    _ => throw _invalid,
  };

  static ArchivedWorkFork? _fork(Object? raw) {
    if (raw == null) return null;
    if (raw case [
      final String branch,
      final String revision,
    ] when _validName(branch) && hash.hasMatch(revision)) {
      return (branch: branch, revision: revision);
    }
    throw _invalid;
  }

  static void _validateForks(Iterable<ArchivedWorkBranch> branches) {
    final byName = {for (final branch in branches) branch.name: branch};
    for (final branch in byName.values) {
      final fork = branch.fork;
      if (fork == null) continue;
      final parent = byName[fork.branch] ?? (throw _invalid);
      final point = parent.history.indexWhere(
        (item) => item.id == fork.revision,
      );
      if (point < 0 || branch.history.length <= point) throw _invalid;
      for (var index = 0; index <= point; index++) {
        if (!_sameChange(parent.history[index], branch.history[index])) {
          throw _invalid;
        }
      }
      final visited = {branch.name};
      var current = parent;
      while (true) {
        if (!visited.add(current.name)) throw _invalid;
        final next = current.fork;
        if (next == null) break;
        current = byName[next.branch] ?? (throw _invalid);
      }
    }
  }

  static bool _sameChange(ArchivedWorkChange left, ArchivedWorkChange right) =>
      left.id == right.id &&
      left.restoredFrom == right.restoredFrom &&
      _sameChapterEdit(left, right);

  static bool _sameChapterEdit(
    ArchivedWorkChange left,
    ArchivedWorkChange right,
  ) =>
      left.chapter == right.chapter &&
      left.chapterRevision == right.chapterRevision &&
      left.sourceText == right.sourceText &&
      left.original == right.original &&
      left.modified == right.modified &&
      left.notes.length == right.notes.length &&
      left.notes.indexed.every(
        (item) => item.$2.digest == right.notes[item.$1].digest,
      );

  static ArchivedWorkChapter _chapter(Object? raw, Set<String> ids) {
    if (raw
        case [
          final String id,
          final String title,
          final String origin,
          final String reference,
        ]
        when hash.hasMatch(id) &&
            hash.hasMatch(reference) &&
            title.isNotEmpty &&
            title == bookLabel(title) &&
            ids.add(id)) {
      _requireDomain(origin);
      return (id: id, title: title, origin: origin, text: reference);
    }
    throw _invalid;
  }

  static ArchivedWorkChange _revision(Object? raw, Set<String> chapters) {
    if (raw
        case [
          final String id,
          final String chapter,
          final String revision,
          final String source,
          final String original,
          final String modified,
          final List notes,
          ...final extra,
        ]
        when hash.hasMatch(id) &&
            chapters.contains(chapter) &&
            [revision, source, original, modified].every(hash.hasMatch) &&
            notes.length <= 200) {
      final restoredFrom = switch (extra) {
        [] => null,
        [final String target] when hash.hasMatch(target) => target,
        _ => throw _invalid,
      };
      final entries = notes
          .map(BookStoryEntry.fromJson)
          .toList(growable: false);
      if (entries.map((entry) => entry.id).toSet().length != entries.length) {
        throw _invalid;
      }
      return (
        id: id,
        chapter: chapter,
        chapterRevision: revision,
        sourceText: source,
        original: original,
        modified: modified,
        notes: List<BookStoryEntry>.unmodifiable(entries),
        restoredFrom: restoredFrom,
      );
    }
    throw _invalid;
  }

  static final hash = RegExp(r'^[0-9a-f]{64}$');
  static void _requireDomain(String origin) {
    if (origin == localTextOrigin) return;
    if (origin.length > 253 ||
        publicBookUri(Uri(scheme: 'https', host: origin)).host != origin) {
      throw _invalid;
    }
  }

  static const _invalid = FormatException('作品包的章节或历史清单无效');
}

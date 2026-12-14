import 'dart:convert';

import 'book.dart' show bookChapterCatalogLimit;
import 'book_text_version.dart';

part 'book_story_conflicts.dart';
part 'book_story_review.dart';

enum BookStoryEntryKind { fact, outline }

typedef StoryChapterWindow = ({int first, int? last});
typedef StoryTextEvidence = ({int start, int end, String digest});

String readStoryTextEvidence(StoryTextEvidence evidence, String body) {
  final (:start, :end, :digest) = evidence;
  if (end <= start ||
      !versionTextBoundary(body, start) ||
      !versionTextBoundary(body, end)) {
    throw const FormatException('设定或提纲的正文证据范围无效');
  }
  final text = body.substring(start, end);
  if (versionTextDigest(text) != digest) {
    throw const FormatException('设定或提纲的证据与正文不匹配');
  }
  return text;
}

final class BookStoryEntry {
  const BookStoryEntry({
    this.id = '',
    required this.kind,
    required this.subject,
    required this.content,
    this.entity = '',
    this.aliases = const [],
    this.property = '',
    this.perspective = '',
    this.revision = '',
    this.checked = false,
    this.locked = false,
    this.dependencies = const {},
    this.activeChapters,
    this.draftEvidence,
    this.retiredFrom,
  });

  final String id, subject, entity, property, content, perspective, revision;
  final BookStoryEntryKind kind;
  final List<String> aliases;
  final bool checked, locked;
  final Map<String, String> dependencies;
  final StoryChapterWindow? activeChapters;
  final StoryTextEvidence? draftEvidence;
  final int? retiredFrom;
  static const maxDependencies = 32;
  static const maxEntityLength = 80;

  String get digest => versionTextDigest(jsonEncode(toJson()));
  String get displayTitle {
    if (kind == BookStoryEntryKind.outline) return subject;
    final name = entity.isEmpty ? subject : '$subject（$entity）';
    return '$name · $property';
  }

  String get searchable => [
    subject,
    if (entity.isNotEmpty) entity,
    ...aliases,
    property,
    perspective,
    content,
  ].join(' ').toLowerCase();
  Set<String> get _names => {
    for (final name in [subject, ...aliases]) name.toLowerCase(),
  };

  bool visibleThrough(int chapter) => (activeChapters?.first ?? 1) <= chapter;

  int get lastActiveChapter {
    final end = activeChapters?.last ?? bookChapterCatalogLimit;
    final retired = retiredFrom;
    return retired != null && retired <= end ? retired - 1 : end;
  }

  bool activeAt(int chapter) =>
      visibleThrough(chapter) && chapter <= lastActiveChapter;

  BookStoryEntry identify(
    String key,
    String version, {
    bool? locked,
    StoryChapterWindow? activeChapters,
    StoryTextEvidence? draftEvidence,
    int? retiredFrom,
  }) => BookStoryEntry(
    id: key,
    kind: kind,
    subject: subject,
    entity: entity,
    property: property,
    perspective: perspective,
    content: content,
    aliases: aliases,
    revision: version,
    checked: checked,
    locked: locked ?? this.locked,
    dependencies: dependencies,
    activeChapters: activeChapters ?? this.activeChapters,
    draftEvidence:
        draftEvidence ?? (version == revision ? this.draftEvidence : null),
    retiredFrom: retiredFrom ?? this.retiredFrom,
  );

  Map<String, Object> toJson() => {
    'id': id,
    'kind': kind.name,
    'subject': subject,
    'property': property,
    'perspective': perspective,
    'content': content,
    'aliases': aliases,
    'revision': revision,
    'checked': checked,
    'locked': locked,
    if (entity.isNotEmpty) 'entity': entity,
    if (activeChapters case final range?)
      'activeChapters': [range.first, range.last],
    if (draftEvidence case final proof?)
      'draftEvidence': [proof.start, proof.end, proof.digest],
    'retiredFrom': ?retiredFrom,
    if (dependencies.isNotEmpty)
      'dependencies': {
        for (final id in dependencies.keys.toList()..sort())
          id: dependencies[id]!,
      },
  };

  factory BookStoryEntry.fromJson(Object? raw) {
    if (raw
        case {
          'id': final String id,
          'kind': final String kind,
          'subject': final String subject,
          'property': final String property,
          'perspective': final String perspective,
          'content': final String content,
          'aliases': final List aliases,
          'revision': final String revision,
          'checked': final bool checked,
          'locked': final bool locked,
        }
        when _digest.hasMatch(id) &&
            _digest.hasMatch(revision) &&
            {'fact', 'outline'}.contains(kind) &&
            _field(subject, 80, required: true) &&
            _field(property, 80, required: kind == 'fact') &&
            _field(perspective, 80) &&
            _field(content, 3000, required: true) &&
            aliases.length <= 12 &&
            aliases.every(
              (alias) => alias is String && _field(alias, 80, required: true),
            )) {
      final fields = raw as Map;
      final window = _readActiveChapters(fields['activeChapters'], kind);
      return BookStoryEntry(
        id: id,
        kind: BookStoryEntryKind.values.byName(kind),
        subject: subject,
        entity: _readEntity(fields['entity'], kind),
        property: property,
        perspective: perspective,
        content: content,
        aliases: List<String>.unmodifiable(aliases),
        revision: revision,
        checked: checked,
        locked: locked,
        dependencies: _dependencyReferences(fields['dependencies'], id),
        activeChapters: window,
        draftEvidence: _readDraftEvidence(
          fields['draftEvidence'],
          allowed: kind == 'fact' || window != null,
        ),
        retiredFrom: _readRetirement(fields['retiredFrom'], kind),
      );
    }
    throw const FormatException('请输入有效的设定或提纲，别名最多 12 个');
  }

  static final _digest = RegExp(r'^[0-9a-f]{64}$');

  static String _readEntity(Object? value, String kind) {
    if (value == null) return '';
    if (value is String &&
        kind == 'fact' &&
        value == value.trim() &&
        _field(value, maxEntityLength, required: true)) {
      return value;
    }
    throw const FormatException('请输入有效的同名区分');
  }

  static StoryChapterWindow? _readActiveChapters(Object? value, String kind) {
    if (value == null) return null;
    if (value case [final int first, final int? last]
        when (kind == 'fact' || last != null) &&
            first >= 1 &&
            first <= bookChapterCatalogLimit &&
            (last == null ||
                last >= first && last <= bookChapterCatalogLimit)) {
      return (first: first, last: last);
    }
    throw const FormatException('设定或提纲的章节范围无效');
  }

  static StoryTextEvidence? _readDraftEvidence(
    Object? value, {
    required bool allowed,
  }) {
    if (value == null) return null;
    if (value case [
      final int start,
      final int end,
      final String digest,
    ] when allowed && start >= 0 && end > start && _digest.hasMatch(digest)) {
      return (start: start, end: end, digest: digest);
    }
    throw const FormatException('设定或提纲的正文证据范围无效');
  }

  static int? _readRetirement(Object? value, String kind) {
    if (value == null) return null;
    if (value is int &&
        kind == 'fact' &&
        value >= 1 &&
        value <= bookChapterCatalogLimit) {
      return value;
    }
    throw const FormatException('设定的废止章节无效');
  }

  static Map<String, String> _dependencyReferences(Object? raw, String owner) {
    if (raw == null) return const {};
    if (raw is! Map || raw.length > maxDependencies) {
      throw const FormatException('依赖设定的引用无效');
    }
    final references = <String, String>{};
    for (final reference in raw.entries) {
      if (reference case MapEntry(
        key: final String id,
        value: final String digest,
      ) when id != owner && _digest.hasMatch(id) && _digest.hasMatch(digest)) {
        references[id] = digest;
      } else {
        throw const FormatException('依赖设定的引用无效');
      }
    }
    return Map.unmodifiable(references);
  }

  static bool _field(String text, int max, {bool required = false}) =>
      text.length <= max && (!required || text.trim().isNotEmpty);
}

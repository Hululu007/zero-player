part of 'book_story_entry.dart';

typedef _FactSpan = ({BookStoryEntry entry, int first, int last});
typedef _FactKey = (String, String, String);

bool storyFactsConflict(BookStoryEntry left, BookStoryEntry right) {
  if (left.id == right.id ||
      left.kind != BookStoryEntryKind.fact ||
      right.kind != BookStoryEntryKind.fact ||
      left.property.toLowerCase() != right.property.toLowerCase() ||
      left.perspective.toLowerCase() != right.perspective.toLowerCase() ||
      left.content == right.content) {
    return false;
  }
  final leftFirst = left.activeChapters?.first ?? 1;
  final rightFirst = right.activeChapters?.first ?? 1;
  final leftLast = left.lastActiveChapter;
  final rightLast = right.lastActiveChapter;
  if (leftLast < leftFirst ||
      rightLast < rightFirst ||
      leftFirst > rightLast ||
      rightFirst > leftLast) {
    return false;
  }
  if (left.entity.isNotEmpty || right.entity.isNotEmpty) {
    return left.entity.toLowerCase() == right.entity.toLowerCase();
  }
  return left._names.intersection(right._names).isNotEmpty;
}

({Set<String> conflicts, Set<String> ambiguousIdentities}) _storyConflicts(
  Iterable<BookStoryEntry> entries,
) {
  final byEntity = <_FactKey, List<_FactSpan>>{};
  final byName =
      <_FactKey, ({List<_FactSpan> legacy, List<_FactSpan> identified})>{};
  for (final entry in entries) {
    if (entry.kind != BookStoryEntryKind.fact) continue;
    final first = entry.activeChapters?.first ?? 1;
    final last = entry.lastActiveChapter;
    if (last < first) continue;
    final span = (entry: entry, first: first, last: last);
    final entity = entry.entity.toLowerCase();
    final property = entry.property.toLowerCase();
    final perspective = entry.perspective.toLowerCase();
    if (entity.isNotEmpty) {
      byEntity.putIfAbsent((entity, property, perspective), () => []).add(span);
    }
    for (final name in entry._names) {
      final group = byName.putIfAbsent((
        name,
        property,
        perspective,
      ), () => (legacy: <_FactSpan>[], identified: <_FactSpan>[]));
      (entity.isEmpty ? group.legacy : group.identified).add(span);
    }
  }

  final conflicts = <String>{};
  final ambiguous = <String>{};
  for (final group in byEntity.values) {
    if (group.length > 1) _collectOverlappingFacts(group, group, conflicts);
  }
  for (final group in byName.values) {
    final (:legacy, :identified) = group;
    if (legacy.length > 1) _collectOverlappingFacts(legacy, legacy, conflicts);
    if (legacy.isNotEmpty && identified.isNotEmpty) {
      _collectOverlappingFacts(legacy, identified, ambiguous);
      _collectOverlappingFacts(identified, legacy, ambiguous);
    }
  }
  return (conflicts: conflicts, ambiguousIdentities: ambiguous);
}

void _collectOverlappingFacts(
  List<_FactSpan> targets,
  List<_FactSpan> candidates,
  Set<String> affected,
) {
  final byStart = [...candidates]..sort((a, b) => a.first.compareTo(b.first));
  final byEnd = [...targets]..sort((a, b) => a.last.compareTo(b.last));
  _FactSpan? longest, alternative;
  var next = 0;

  // For each span, consider only candidates that start before its end. The
  // two longest ends with different values suffice to test for an overlap.
  for (final span in byEnd) {
    while (next < byStart.length && byStart[next].first <= span.last) {
      final candidate = byStart[next++];
      if (longest == null || candidate.last > longest.last) {
        if (longest?.entry.content != candidate.entry.content) {
          alternative = longest;
        }
        longest = candidate;
      } else if (longest.entry.content != candidate.entry.content &&
          (alternative == null || candidate.last > alternative.last)) {
        alternative = candidate;
      }
    }
    final other = longest?.entry.content == span.entry.content
        ? alternative
        : longest;
    if (other != null && other.last >= span.first) affected.add(span.entry.id);
  }
}

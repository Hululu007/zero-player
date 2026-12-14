part of 'book_story_entry.dart';

final class BookStoryReview {
  const BookStoryReview({
    required this.checked,
    required this.conflicting,
    required this.identityNeedsReview,
    required this.dependencyNeedsReview,
  });

  final bool checked, conflicting, identityNeedsReview, dependencyNeedsReview;

  String get label => conflicting
      ? '可能冲突'
      : identityNeedsReview
      ? '同名待核对'
      : dependencyNeedsReview
      ? '依赖待核对'
      : checked
      ? '已核对'
      : '待核对';
}

/// Use only the facts and source revisions visible in the chosen scope.
Map<String, BookStoryReview> reviewBookStory(
  Iterable<({BookStoryEntry entry, String revision})> notes,
) {
  final byId = {for (final note in notes) note.entry.id: note};
  final (:conflicts, :ambiguousIdentities) = _storyConflicts(
    byId.values.map((note) => note.entry),
  );
  final proofCache = <String, String>{};
  final dependents = <String, List<String>>{};
  final pending = {...conflicts, ...ambiguousIdentities};
  final affected = <String>{};
  for (final note in byId.values) {
    final entry = note.entry;
    if (!entry.checked || entry.revision != note.revision) {
      pending.add(entry.id);
    }
    for (final reference in entry.dependencies.entries) {
      final source = byId[reference.key];
      if (source == null ||
          proofCache.putIfAbsent(reference.key, () => source.entry.digest) !=
              reference.value) {
        pending.add(entry.id);
        affected.add(entry.id);
      } else {
        dependents.putIfAbsent(reference.key, () => []).add(entry.id);
      }
    }
  }
  final queue = pending.toList();
  for (var cursor = 0; cursor < queue.length; cursor++) {
    for (final dependent in dependents[queue[cursor]] ?? const <String>[]) {
      affected.add(dependent);
      if (pending.add(dependent)) queue.add(dependent);
    }
  }
  return {
    for (final id in byId.keys)
      id: BookStoryReview(
        checked: !pending.contains(id),
        conflicting: conflicts.contains(id),
        identityNeedsReview: ambiguousIdentities.contains(id),
        dependencyNeedsReview: affected.contains(id),
      ),
  };
}

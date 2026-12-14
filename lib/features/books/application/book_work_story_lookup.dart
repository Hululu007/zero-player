import 'dart:convert';

import '../domain/book_search.dart';
import 'book_chapter_variants.dart';

enum BookWorkStoryReferenceState {
  confirmed('依据已核对'),
  unchecked('所用设定待核对'),
  changed('所用设定已变化'),
  absent('所选范围内缺少依据');

  const BookWorkStoryReferenceState(this.label);
  final String label;
}

typedef BookWorkStoryReference = ({
  BookWorkStoryNote owner,
  BookWorkStoryNote? source,
  BookWorkStoryReferenceState state,
});

typedef BookWorkStoryHit = ({BookWorkStoryNote note, BookWorkStoryNote? basis});

/// Resolves references only among notes already admitted for the chosen range.
final class BookWorkStoryLookup {
  BookWorkStoryLookup(this._notes)
    : _byId = {for (final note in _notes) note.entry.id: note};

  final List<BookWorkStoryNote> _notes;
  final Map<String, BookWorkStoryNote> _byId;
  final _digests = <String, String>{};
  late final _users = _indexUsers();

  Iterable<BookWorkStoryReference> trace(BookWorkStoryNote note) sync* {
    final queue = [note];
    final visited = {note.entry.id};
    for (var cursor = 0; cursor < queue.length; cursor++) {
      final owner = queue[cursor];
      for (final saved in owner.entry.dependencies.entries) {
        final source = _byId[saved.key];
        final state = _referenceState(source, saved.value);
        yield (owner: owner, source: source, state: state);
        if (source != null &&
            state != BookWorkStoryReferenceState.changed &&
            visited.add(source.entry.id)) {
          queue.add(source);
        }
      }
    }
  }

  BookWorkStoryReferenceState _referenceState(
    BookWorkStoryNote? source,
    String saved,
  ) {
    if (source == null) return BookWorkStoryReferenceState.absent;
    final entry = source.entry;
    if (_digests.putIfAbsent(entry.id, () => entry.digest) != saved) {
      return BookWorkStoryReferenceState.changed;
    }
    return source.review.checked
        ? BookWorkStoryReferenceState.confirmed
        : BookWorkStoryReferenceState.unchecked;
  }

  Iterable<BookWorkStoryHit> search(
    BookStoryQuery query, {
    bool related = false,
  }) sync* {
    if (!related || query.termCount < 2) {
      for (final note in _notes) {
        if (query.matches(note.entry, chapterTitle: note.chapter.title)) {
          yield (note: note, basis: null);
        }
      }
      return;
    }
    final missing = {
      for (final note in _notes)
        note.entry.id: query.missingTerms(
          note.entry,
          chapterTitle: note.chapter.title,
        ),
    };
    final unmatched = <String, ({Set<String> terms, Set<String> targets})>{};
    for (final note in _notes) {
      final terms = missing[note.entry.id]!;
      if (terms.isEmpty) {
        yield (note: note, basis: null);
      } else if (terms.length < query.termCount &&
          note.entry.dependencies.isNotEmpty) {
        unmatched
            .putIfAbsent(
              jsonEncode(terms.toList(growable: false)),
              () => (terms: terms, targets: <String>{}),
            )
            .targets
            .add(note.entry.id);
      }
    }
    final bases = <String, BookWorkStoryNote>{};
    for (final group in unmatched.values) {
      _matchBases(group.terms, group.targets, missing, bases);
    }
    for (final note in _notes) {
      if (bases[note.entry.id] case final basis?) {
        yield (note: note, basis: basis);
      }
    }
  }

  Map<String, List<String>> _indexUsers() {
    final users = <String, List<String>>{};
    for (final note in _notes) {
      for (final ref in note.entry.dependencies.entries) {
        final state = _referenceState(_byId[ref.key], ref.value);
        if (state == BookWorkStoryReferenceState.confirmed ||
            state == BookWorkStoryReferenceState.unchecked) {
          users.putIfAbsent(ref.key, () => []).add(note.entry.id);
        }
      }
    }
    return users;
  }

  void _matchBases(
    Set<String> terms,
    Set<String> targets,
    Map<String, Set<String>> missing,
    Map<String, BookWorkStoryNote> found,
  ) {
    final seeds = _notes
        .where((note) => !missing[note.entry.id]!.any(terms.contains))
        .toList(growable: false);
    final seen = <String>{};
    // All targets in a group lack the same terms. Walk reverse references
    // once from matching notes, preferring checked evidence when available.
    for (final checked in [true, false]) {
      if (targets.isEmpty) return;
      final queue = <({String id, BookWorkStoryNote basis})>[
        for (final seed in seeds)
          if (seed.review.checked == checked && seen.add(seed.entry.id))
            (id: seed.entry.id, basis: seed),
      ];
      for (var i = 0; i < queue.length; i++) {
        final (:id, :basis) = queue[i];
        if (targets.remove(id)) found[id] = basis;
        if (targets.isEmpty) return;
        for (final user in _users[id] ?? const <String>[]) {
          if (seen.add(user)) queue.add((id: user, basis: basis));
        }
      }
    }
  }
}

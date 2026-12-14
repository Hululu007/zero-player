part of 'book_work_reading.dart';

typedef BookWorkWritingCounts = ({
  int adopted,
  int review,
  int unwritten,
  int unavailable,
});

/// Numeric progress derived from a pinned edition within the selected scope.
/// Each outline can query the same chapter counts and first eligible window.
final class BookWorkWritingProgress {
  BookWorkWritingProgress._(
    this.through,
    this._adopted,
    this._review,
    this._unavailable,
    this._unwritten,
  );

  final int through;
  final List<int> _adopted, _review, _unavailable, _unwritten;

  BookWorkWritingCounts counts({int first = 1, int? last}) {
    final end = (last ?? through).clamp(0, through);
    final start = first > 1 ? first - 1 : 0;
    if (start >= end) {
      return (adopted: 0, review: 0, unwritten: 0, unavailable: 0);
    }
    final adopted = _adopted[end] - _adopted[start];
    final review = _review[end] - _review[start];
    final unavailable = _unavailable[end] - _unavailable[start];
    return (
      adopted: adopted,
      review: review,
      unwritten: end - start - adopted - review - unavailable,
      unavailable: unavailable,
    );
  }

  ({int first, int last, int factsFrom})? nextRange(int first, int last) {
    if (first < 1 || last < first) return null;
    final found = _firstAtOrAfter(first);
    if (found == _unwritten.length || _unwritten[found] > last) return null;
    final start = _unwritten[found];
    var end = start;
    for (
      var i = found + 1;
      i < _unwritten.length && i - found < BookWorkStageCheckpoint.maxChapters;
      i++
    ) {
      final next = _unwritten[i];
      if (next > last || next != end + 1) break;
      end = next;
    }
    return (
      first: start,
      last: end,
      factsFrom: start > first ? start - 1 : first,
    );
  }

  int _firstAtOrAfter(int number) {
    var low = 0;
    var high = _unwritten.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (_unwritten[middle] < number) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low;
  }
}

extension BookWorkWriting on BookWorkReading {
  Future<List<BookWorkStoryNote>> writingOutlines(
    int through,
    CancellationToken token,
  ) async {
    if (_loadWritingOutlines case final load?) return load(through, token);
    final story = await storyIndex(1, through, token);
    return [
      for (final note in story.notes)
        if (note.entry.kind == BookStoryEntryKind.outline &&
            note.entry.activeChapters?.last != null)
          note,
    ];
  }

  BookWorkWritingProgress writingProgress(
    int through, {
    CancellationToken? token,
  }) {
    RangeError.checkValueInInterval(through, 1, chapters.length);
    token?.check();
    final vault = books.store.vault;
    if (!allowed || (vault.isPrivate(book.id) && !vault.unlocked)) {
      throw const ContentBlocked();
    }
    final adopted = List<int>.filled(through + 1, 0);
    final review = List<int>.filled(through + 1, 0);
    final unavailable = List<int>.filled(through + 1, 0);
    final unwritten = <int>[];
    final changed = _chaptersWithChangedStageInputs;
    final visible = {
      for (final chapter in books.visibleCatalogChapters(
        book,
        chapters.take(through).where((item) => _readable.contains(item.id)),
      ))
        chapter.id,
    };
    for (var i = 1; i <= through; i++) {
      token?.check();
      final chapter = chapters[i - 1];
      adopted[i] = adopted[i - 1];
      review[i] = review[i - 1];
      unavailable[i] = unavailable[i - 1];
      if (!visible.contains(chapter.id)) {
        unavailable[i]++;
      } else if (!hasAdopted(chapter)) {
        unwritten.add(i);
      } else if (changed.contains(
        recovered == null ? chapter.id : chapter.uri.fragment,
      )) {
        review[i]++;
      } else {
        adopted[i]++;
      }
    }
    return BookWorkWritingProgress._(
      through,
      adopted,
      review,
      unavailable,
      unwritten,
    );
  }
}

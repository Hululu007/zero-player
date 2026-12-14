import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_work_story_lookup.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_search.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';

const _version = 'version';

BookStoryEntry _fact(
  String id,
  String subject,
  String text, {
  String entity = '',
  List<String> aliases = const [],
  List<BookStoryEntry> sources = const [],
  bool checked = true,
}) => BookStoryEntry(
  id: id,
  revision: _version,
  kind: BookStoryEntryKind.fact,
  subject: subject,
  entity: entity,
  aliases: aliases,
  property: '流转',
  content: text,
  checked: checked,
  dependencies: {for (final source in sources) source.id: source.digest},
);

BookWorkStorySource _at(BookStoryEntry entry, int chapter) => (
  entry: entry,
  revision: _version,
  chapter: BookChapter(
    '${chapter < 3 ? '第一卷' : '第二卷'} 第 $chapter 章',
    Uri.parse('https://story-chain.example/chapters/$chapter'),
  ),
);

void main() {
  test(
    'explicit references link names across volumes without guessing identities',
    _verifyStoryReferenceLookup,
  );
  test(
    'related lookup indexes a 10000-note chain once',
    _measureStoryReferenceLookup,
  );
}

void _verifyStoryReferenceLookup() {
  final guard = _fact(
    'guard',
    '阿青',
    '她在渡口交接铜钥。',
    entity: '北门的阿青',
    aliases: ['青姐'],
  );
  final boatman = _fact('boat', '阿青', '她转交船牌。', entity: '河口的阿青');
  final middle = _fact(
    'middle',
    '继承资格',
    '接收资格待确认。',
    sources: [guard],
    checked: false,
  );
  final transfer = _fact('transfer', '祖传印信', '郡守接收印信。', sources: [middle]);
  final records = [
    _at(guard, 1),
    _at(boatman, 2),
    _at(middle, 2),
    _at(transfer, 3),
  ];
  final notes = reviewWorkStoryNotes(records);
  final lookup = BookWorkStoryLookup(notes);
  final query = BookStoryQuery('第二卷 青姐 印信');
  expect(lookup.search(query), isEmpty);
  final hit = lookup.search(query, related: true).single;
  expect(hit.note.entry.id, transfer.id);
  expect(hit.note.review.dependencyNeedsReview, isTrue);
  expect(hit.basis!.entry.id, guard.id);
  final trace = lookup.trace(hit.note).toList();
  expect(trace.map((item) => item.source?.entry.id), [middle.id, guard.id]);
  expect(trace.first.state, BookWorkStoryReferenceState.unchecked);
  expect(lookup.search(BookStoryQuery('青姐 船牌'), related: true), isEmpty);
  expect(
    lookup
        .search(BookStoryQuery('她'), related: true)
        .map((row) => row.note.entry.id),
    [guard.id, boatman.id],
  );
  expect(
    lookup
        .search(BookStoryQuery('青姐 青姐'), related: true)
        .map((row) => row.note.entry.id),
    [guard.id],
  );
  final earlier = BookWorkStoryLookup(notes.take(3).toList());
  expect(earlier.search(query, related: true), isEmpty);
  final narrowed = BookWorkStoryLookup(
    reviewWorkStoryNotes(records.skip(3).toList()),
  );
  expect(
    narrowed
        .trace(narrowed.search(BookStoryQuery('印信')).single.note)
        .single
        .state,
    BookWorkStoryReferenceState.absent,
  );
  expect(narrowed.search(query, related: true), isEmpty);
  final editedGuard = _fact(
    'guard',
    '阿青',
    '更正后的渡口记录。',
    entity: '北门的阿青',
    aliases: ['青姐'],
  );
  final after = BookWorkStoryLookup(
    reviewWorkStoryNotes([_at(editedGuard, 1), ...records.skip(1)]),
  );
  expect(after.search(query, related: true), isEmpty);
  expect(
    after.trace(after.search(BookStoryQuery('印信')).single.note).last.state,
    BookWorkStoryReferenceState.changed,
  );
  debugPrintSynchronously(
    'ZP_STORY_REFERENCE_LOOKUP crossVolume=1 alias=1 homonym=0 pronounCandidates=2 missingHidden=true staleHidden=true uncheckedTagged=true',
  );
}

void _measureStoryReferenceLookup() {
  final first = _fact('root', '渡口巡守', '原始通行记录。', aliases: ['青姐']);
  final sources = [_at(first, 1)];
  var previous = first;
  for (var chapter = 2; chapter <= 10000; chapter++) {
    final note = _fact(
      'note-$chapter',
      '印信记录 $chapter',
      '此处有交接记录。',
      sources: [previous],
    );
    sources.add(_at(note, chapter));
    previous = note;
  }
  final index = BookWorkStoryLookup(reviewWorkStoryNotes(sources));
  final query = BookStoryQuery('印信 青姐');
  final samples = <int>[];
  for (var i = 0; i < 5; i++) {
    final timer = Stopwatch()..start();
    final matches = index.search(query, related: true).toList();
    timer.stop();
    samples.add(timer.elapsedMilliseconds);
    expect(matches.length, 9999);
    expect(matches.last.note.entry.id, 'note-10000');
    expect(matches.last.basis!.entry.id, first.id);
  }
  debugPrintSynchronously(
    'ZP_STORY_REFERENCE_SCALE ${jsonEncode({'notes': sources.length, 'matches': 9999, 'elapsedMs': samples})}',
  );
}

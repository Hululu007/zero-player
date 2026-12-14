import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_work_stage.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_work_archive.dart';

const deepWorkEditCount = 144;
const deepWorkFirstEdit = 9800;

String deepWorkDraft(int number) => '第 $number 章采用稿，守门人留下新的灯号😊。';

Future<BookWorkBranch> appendDeepWorkEdits(
  BookChapterVariants variants,
  BookWorkBranch branch,
  List<BookChapter> catalog,
  CancellationToken token, {
  required int first,
  required int last,
}) async {
  final snapshots = BookReadingSnapshotReader(variants.books);
  var head = branch;
  for (
    var start = first;
    start <= last;
    start += BookWorkStageScope.maxChapters
  ) {
    final scope = liveWorkReadingScope(head.id, head.head!);
    final changes = <BookWorkStageChange>[];
    for (var offset = 0; offset < BookWorkStageScope.maxChapters; offset++) {
      final number = start + offset;
      if (number > last) break;
      final chapter = catalog[number - 1];
      final base = await snapshots.readLocal(variants.book, chapter, token);
      changes.add((
        chapter: chapter,
        anchor: workDraftChapter(
          variants.book.id,
          chapter.id,
          scope,
          base.body,
        ).anchor(chapter.id, 0, base.body.length),
        draft: deepWorkDraft(number),
        summary: null,
        pendingChecks: [if (offset == 0) '第 $number 章灯号应用场合待核对'],
      ));
    }
    head = await variants.adoptWorkStage(
      expected: head,
      chapters: changes,
      revalidate: () async => token.check(),
      token: token,
    );
  }
  return head;
}

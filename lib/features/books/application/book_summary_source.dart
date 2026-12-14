import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_text_version.dart';
import 'book_reading_snapshot.dart';
import 'book_work_reading.dart';

bool supportsWorkSummary(BookWorkReading work) =>
    work.live != null &&
    work.book.kind == BookKind.text &&
    work.book.sourceId != 'local';

String? workSummaryProof(BookWorkReading work, BookChapter chapter) =>
    work.canOpen(chapter)
    ? versionTextDigest('${work.scope}\n${chapter.id}')
    : null;

Future<BookReadingSnapshot> readBookSummarySnapshot(
  BooksRepository books,
  Book book,
  BookChapter chapter,
  CancellationToken token, {
  BookWorkReading? work,
  bool allowPrivate = true,
}) async {
  if (work == null) {
    final reader = BookReadingSnapshotReader(books);
    return allowPrivate
        ? reader.readLocal(book, chapter, token)
        : reader.read(book, chapter, token);
  }
  token.check();
  if (!supportsWorkSummary(work) ||
      !identical(work.books, books) ||
      work.book.id != book.id ||
      !work.allowed) {
    throw const ContentBlocked();
  }
  final vault = books.store.vault;
  if (!allowPrivate) {
    await vault.ensureLoaded();
    if (vault.isPrivate(book.id)) throw const ContentBlocked();
  }
  final proof = workSummaryProof(work, chapter);
  if (proof == null) throw const FormatException('此分支版本缺少可总结的章节');
  final text = await work.read(chapter, token);
  if (!allowPrivate && vault.isPrivate(book.id)) throw const ContentBlocked();
  return BookReadingSnapshot.pinnedText(
    baseId: book.id,
    chapterId: chapter.id,
    edition: work.scope,
    body: text.body,
    proofFingerprint: proof,
  );
}

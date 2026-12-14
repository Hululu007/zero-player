import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_prompt_template.dart';
import '../domain/book_text_version.dart';
import 'book_reading_assistant.dart';
import 'book_reading_snapshot.dart';
import 'book_summary_source.dart';
import 'book_work_reading.dart';

final class BookChapterSummary {
  const BookChapterSummary(this.books, this.assistant);

  final BooksRepository books;
  final BookReadingAssistant assistant;

  static const instruction = '概括这段正文中发生的事与已说明的结论，保留人名与数字';

  Stream<BookAssistantResult> run({
    required Book book,
    required BookChapter chapter,
    required BookReadingSnapshot snapshot,
    required List<VersionAnchor> blocks,
    required CancellationToken token,
    required bool Function() allowed,
    required Future<bool> Function() canDispatch,
    bool cacheOnly = false,
    BookPromptTemplate? promptTemplate,
    BookWorkReading? work,
  }) async* {
    void require() {
      token.check();
      if (!allowed()) throw const RequestCancelled();
      books.requireBook(book, chapter);
    }

    void check(String text) {
      require();
      if (!books.policy.textAllowed(text)) throw const ContentBlocked();
    }

    Future<void> validate() async {
      require();
      final current = await readBookSummarySnapshot(
        books,
        book,
        chapter,
        token,
        work: work,
      );
      require();
      if (current.proofFingerprint != snapshot.proofFingerprint ||
          current.chapter.displayVersion != snapshot.chapter.displayVersion) {
        throw const FormatException('本章正文已变化，请重新打开摘要');
      }
    }

    if (blocks.isEmpty) throw const FormatException('本章没有可总结的正文');
    for (final block in blocks) {
      require();
      if (!snapshot.chapter.resolves(block)) {
        throw const FormatException('摘要引用超出当前章节');
      }
      final complete = await assistant.run(
        store: books.store,
        book: book,
        selection: block,
        purpose: BookAssistantPurpose.summary,
        input: instruction,
        promptTemplate: promptTemplate,
        token: token,
        check: check,
        validateSource: validate,
        beforeDispatch: () async {
          if (cacheOnly) throw const FormatException('当前显示版本的摘要待生成');
          if (!await canDispatch()) {
            throw const FormatException('当前为计费网络，摘要已暂停');
          }
          require();
        },
      );
      require();
      yield complete;
    }
  }
}

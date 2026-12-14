import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_prompt_template.dart';
import '../domain/book_text_version.dart';
import 'book_reading_assistant.dart';
import 'book_translation_glossary.dart';
import 'book_reading_snapshot.dart';

typedef BookTranslationBlock = ({
  VersionAnchor original,
  String translated,
  int index,
  int total,
});

typedef BookTranslationEstimate = ({int requests, int characters});

/// Completed blocks are the assistant's durable results. The same chapter,
/// display version, provider and language reconstruct the queue after restart.
final class BookChapterTranslation {
  const BookChapterTranslation(this.books, this.assistant);
  final BooksRepository books;
  final BookReadingAssistant assistant;

  Future<BookTranslationEstimate> estimate({
    required Book book,
    required List<BookChapter> chapters,
    required String language,
    required CancellationToken token,
    required void Function() check,
    BookGlossarySnapshot? glossary,
    BookPromptTemplate? promptTemplate,
  }) async {
    final target = language.trim();
    if (target.isEmpty || target.length > BookReadingAssistant.maxInputLength) {
      throw const FormatException('请输入有效的目标语言');
    }
    var requests = 0;
    var characters = 0;
    final terms =
        glossary ??
        await BookTranslationGlossary(books.store).load(book, check);
    final reader = BookReadingSnapshotReader(books);
    for (final chapter in chapters) {
      check();
      final snapshot = await reader.readLocal(book, chapter, token);
      final blocks = _blocks(snapshot.chapter);
      if (blocks.isEmpty) throw const FormatException('选定范围中有章节缺少正文');
      for (final block in blocks) {
        requests++;
        final glossary = terms.forText(target, block.quote);
        final termCharacters = BookAssistantPrompt.termCharacters(glossary);
        if (termCharacters > BookReadingAssistant.maxTermCharacters) {
          throw const FormatException('一个分段的术语超过单次用量，请缩小翻译范围');
        }
        final prompt = assistant.renderCustomPrompt(
          BookAssistantPurpose.translation,
          block.quote,
          target,
          glossary,
          promptTemplate,
        );
        characters += BookAssistantPrompt.countCharacters(
          block.quote,
          target,
          glossary,
          prompt,
        );
      }
    }
    check();
    return (requests: requests, characters: characters);
  }

  Stream<BookTranslationBlock> run({
    required Book book,
    required BookChapter chapter,
    required String language,
    required CancellationToken token,
    required bool Function() allowed,
    required Future<bool> Function() canDispatch,
    Future<void> Function()? validatePlan,
    BookGlossarySnapshot? glossary,
    BookPromptTemplate? promptTemplate,
  }) async* {
    final reader = BookReadingSnapshotReader(books);
    void require() {
      token.check();
      if (!allowed()) throw const RequestCancelled();
      books.requireBook(book, chapter);
    }

    token.check();
    if (!allowed()) throw const RequestCancelled();
    final snapshot = await reader.readLocal(book, chapter, token);
    await validatePlan?.call();
    require();
    final frozen = snapshot.chapter;
    final terms =
        glossary ??
        await BookTranslationGlossary(books.store).load(book, require);
    final blocks = _blocks(frozen);
    if (blocks.isEmpty) throw const FormatException('本章没有可翻译的正文');

    void check(String value) {
      require();
      if (!books.policy.textAllowed(value)) throw const ContentBlocked();
    }

    Future<void> validateSource() async {
      require();
      final current = await reader.readLocal(book, chapter, token);
      await validatePlan?.call();
      if (frozen.displayVersion != current.chapter.displayVersion) {
        throw const FormatException('本章显示版本已变化，请重新打开翻译');
      }
      require();
    }

    for (final (index, original) in blocks.indexed) {
      require();
      final result = await assistant.run(
        store: books.store,
        book: book,
        selection: original,
        purpose: BookAssistantPurpose.translation,
        input: language,
        promptTemplate: promptTemplate,
        glossary: terms.forText(language, original.quote),
        token: token,
        check: check,
        validateSource: validateSource,
        beforeDispatch: () async {
          if (!await canDispatch()) {
            throw const FormatException('当前为计费网络，章节翻译已暂停');
          }
          require();
        },
      );
      require();
      yield (
        original: original,
        translated: result.text,
        index: index,
        total: blocks.length,
      );
    }
  }

  static List<VersionAnchor> _blocks(VersionChapter chapter) => chapter
      .blocks(BookReadingAssistant.chapterBlockLength)
      .toList(growable: false);
}

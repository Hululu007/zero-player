import 'dart:convert';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_chapter_writing.dart';
import '../domain/book_text_version.dart';
import 'book_model_authorization.dart';
import 'book_reading_assistant.dart';
import 'book_reading_snapshot.dart';

/// An authored chapter has no download proof. It lives with the book's notes
/// and never changes the source catalogue, failure list or offline pointers.
final class WrittenChapter {
  const WrittenChapter(
    this.mode,
    this.targetId,
    this.title,
    this.text,
    this.created,
  );
  final ChapterWritingMode mode;
  final String targetId, title, text;
  final int created;
  String get id => versionTextDigest(jsonEncode(toJson()));
  Map<String, Object> toJson() => {
    'mode': mode.name,
    'targetId': targetId,
    'title': title,
    'text': text,
    'created': created,
  };

  static WrittenChapter fromJson(Object? raw) {
    if (raw case {
      'mode': final String mode,
      'targetId': final String id,
      'title': final String title,
      'text': final String text,
      'created': final int created,
    } when text.length <= 24000 && title.length <= 300 && id.isNotEmpty) {
      for (final value in ChapterWritingMode.values) {
        if (value.name == mode) {
          return WrittenChapter(value, id, title, text, created);
        }
      }
    }
    throw const FormatException('无法识别已保存的 AI 章节');
  }
}

final class BookChapterWriter {
  BookChapterWriter(this.books, this.book, this.token, this.allowed);
  final BooksRepository books;
  final Book book;
  final CancellationToken token;
  final bool Function() allowed;
  String get _key => 'books_written_chapters:${book.id}';

  void check([String value = '']) {
    token.check();
    if (books.closing || !allowed()) throw const RequestCancelled();
    if (book.kind != BookKind.text ||
        book.sourceId == 'local' ||
        !books.bookAllowed(book) ||
        !books.kindAllowed(book.kind) ||
        books.policy.supervision.corrupted ||
        books.store.vault.isPrivate(book.id) && !books.store.vault.unlocked ||
        value.isNotEmpty && !books.policy.textAllowed(value)) {
      throw const ContentBlocked();
    }
  }

  Future<List<WrittenChapter>> _stored() async {
    check();
    final data = await books.store.readBookValue(book, _key);
    check();
    if (data == null) return [];
    if (data is! List || data.length > 128) {
      throw const FormatException('AI 章节记录损坏');
    }
    return data.map(WrittenChapter.fromJson).toList();
  }

  Future<List<WrittenChapter>> list() async {
    await books.ensureSourceRiskLoaded();
    await books.store.vault.ensureLoaded();
    final rows = await _stored();
    return rows
        .where(
          (entry) =>
              books.policy.textAllowed(entry.title) &&
              books.policy.textAllowed(entry.text),
        )
        .toList();
  }

  Future<void> remove(WrittenChapter entry) => books.store.db.atomic(() async {
    final rows = await _stored();
    rows.removeWhere((e) => e.id == entry.id);
    check();
    books.store.db.beforeCommit(check);
    await books.store.writeBookValue(book, _key, [
      for (final row in rows) row.toJson(),
    ]);
  });

  Future<ChapterWritingSession> prepare(
    ChapterWritingMode mode,
    String targetId,
  ) async {
    final prompt = await _material(mode, targetId);
    return ChapterWritingSession._(this, mode, targetId, prompt);
  }

  Future<ChapterWritingPrompt> _material(
    ChapterWritingMode mode,
    String targetId,
  ) async {
    await books.ensureSourceRiskLoaded();
    final store = books.store;
    final entry = await store.entry(book) ?? await store.detachedEntry(book);
    check();
    if (store.vault.isPrivate(book.id)) {
      throw const ContentBlocked('私密书籍不向模型发送正文');
    }
    if (entry == null) throw const FormatException('请先下载参考章节');
    final index = entry.chapters.indexWhere(
      (chapter) => chapter.id == targetId,
    );
    if (index < 0) throw const FormatException('目录已变化，请重新选择章节');
    final target = entry.chapters[index];
    books.requireBook(book, target);
    final saved = await store.savedText(book);
    final gaps = mode == ChapterWritingMode.gap;
    if (gaps == saved.contains(targetId)) {
      throw FormatException(gaps ? '本章已有正文，请选择补全本章' : '请先下载要衔接的章节');
    }
    if (gaps) {
      final blocked = await store.readBookValue(
        book,
        'books_download_blocked:${book.id}',
      );
      if (blocked is Map && blocked.containsKey(targetId)) {
        throw const ContentBlocked('过滤跳过的章节请先到下载管理复核');
      }
    }
    Future<VersionAnchor?> excerpt(int start, int step) async {
      for (var i = start; i >= 0 && i < entry.chapters.length; i += step) {
        final chapter = entry.chapters[i];
        if (!saved.contains(chapter.id)) continue;
        final snapshot = await BookReadingSnapshotReader.forChapterWriting(
          books,
        ).read(book, chapter, token);
        check();
        final text = snapshot.body;
        var from = step < 0 ? (text.length - 3000).clamp(0, text.length) : 0;
        var to = step < 0 ? text.length : text.length.clamp(0, 3000);
        if (!versionTextBoundary(text, from)) from++;
        if (!versionTextBoundary(text, to)) to--;
        final anchor = snapshot.chapterAnchor(from, to);
        check(anchor.quote);
        return anchor;
      }
      return null;
    }

    final before = await excerpt(gaps ? index - 1 : index, -1);
    final after = gaps ? await excerpt(index + 1, 1) : null;
    if (before == null && after == null) {
      throw const FormatException('请先下载至少一章可核验的参考正文');
    }
    check();
    return ChapterWritingPrompt(mode, target.title, before, after);
  }

  Future<WrittenChapter> _save(
    ChapterWritingSession session,
    String title,
    String text,
  ) => books.store.db.atomic(() async {
    await session.verify();
    if (title.isEmpty ||
        title.length > 300 ||
        text.isEmpty ||
        text.length > 24000) {
      throw const FormatException('请填写标题，正文限 1–24000 字符');
    }
    check(title);
    check(text);
    final record = WrittenChapter(
      session.mode,
      session.targetId,
      title,
      text,
      DateTime.now().millisecondsSinceEpoch,
    );
    final rows = await _stored();
    if (rows.any(
      (r) =>
          r.targetId == record.targetId &&
          r.mode == record.mode &&
          r.text == text &&
          r.title == title,
    )) {
      throw const FormatException('这一稿已经保存');
    }
    final values = [record.toJson(), for (final row in rows) row.toJson()];
    if (values.length > 128 ||
        utf8.encode(jsonEncode(values)).length > 4 * 1024 * 1024) {
      throw const FormatException('本书 AI 章节空间已满，请先整理旧稿');
    }
    books.store.db.beforeCommit(() {
      check(title);
      check(text);
      if (books.store.vault.isPrivate(book.id)) throw const ContentBlocked();
    });
    await books.store.writeBookValue(book, _key, values);
    return record;
  });
}

final class ChapterWritingSession {
  ChapterWritingSession._(this.writer, this.mode, this.targetId, this.prompt);
  final BookChapterWriter writer;
  final ChapterWritingMode mode;
  final String targetId;
  final ChapterWritingPrompt prompt;

  Future<VersionAnchor> verify() async {
    final current = await writer._material(mode, targetId);
    if (current.digest != prompt.digest) {
      throw const FormatException('参考正文或目录已变化，请重新生成');
    }
    return current.primary;
  }

  void check([String value = '']) {
    writer.check(value);
    if (writer.books.store.vault.isPrivate(writer.book.id)) {
      throw const ContentBlocked();
    }
    writer.check(prompt.target);
    writer.check(prompt.before?.quote ?? '');
    writer.check(prompt.after?.quote ?? '');
  }

  late final authorization = BookModelAuthorization(
    defaults: writer.books.modelBindings!,
    policy: writer.books.modelSharingPolicy!(),
    store: writer.books.store,
    book: writer.book,
    selection: prompt.primary,
    checkScope: check,
    validateSource: verify,
  );

  bool supports(BookModelPreflight plan) =>
      writer.books.configuredAssistant?.supports(
        plan,
        chapterWriting: prompt,
      ) ==
      true;
  BookConfiguredSelection open(BookModelPreflight plan) => writer
      .books
      .configuredAssistant!
      .open(authorization, plan, check, chapterWriting: prompt);
  Future<String> generateLocal(String instruction) async {
    check(instruction);
    final assistant = writer.books.readingAssistant;
    if (assistant == null ||
        !assistant.supports(BookAssistantPurpose.creative)) {
      throw const FormatException('本机未启用创作模型');
    }
    final result = await assistant.run(
      store: writer.books.store,
      book: writer.book,
      selection: prompt.primary,
      purpose: BookAssistantPurpose.creative,
      input: instruction,
      token: writer.token,
      check: check,
      validateSource: () async {
        await verify();
      },
      chapterWriting: prompt,
    );
    await verify();
    check(result.text);
    return result.text;
  }

  Future<WrittenChapter> save(String title, String text) =>
      writer._save(this, title.trim(), text.trim());
}

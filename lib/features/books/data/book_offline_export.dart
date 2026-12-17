import 'dart:convert';
import 'dart:io';

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/protected_book_export.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../domain/book.dart';
import '../domain/book_text_version.dart';
import 'book_catalog_rebuild.dart';
import 'book_comic_export.dart';
import 'book_download_evidence.dart';
import 'books_repository.dart';
import 'local_book_library.dart';

enum BookTextExportFormat {
  plainText('txt', 'text/plain'),
  markdown('md', 'text/markdown');

  const BookTextExportFormat(this.extension, this.mime);

  final String extension, mime;
}

typedef BookOfflineChapterEdit = ({
  String chapterId,
  String sourceDigest,
  String? proofFingerprint,
  String original,
  String modified,
});
typedef BookOfflineTextVersion = ({
  String label,
  List<BookOfflineChapterEdit> chapters,
});

final class BookOfflineExport {
  const BookOfflineExport(this.books, {this.output});

  final BooksRepository books;
  final ProtectedBookExport? output;

  bool canSavePinnedEdition(Book book) =>
      (isArchivedBookWork(book) || supportsLocalTextBranches(book)) &&
      books.bookAllowed(book) &&
      !books.policy.supervision.enabled &&
      !books.policy.supervision.corrupted &&
      !books.store.vault.isPrivate(book.id);

  Future<int> savePinnedEdition(
    Book book,
    String label,
    List<BookChapter> chapters,
    CancellationToken token, {
    required bool Function() visible,
    required BookTextExportFormat format,
    required bool localText,
    required Future<String> Function(BookChapter, CancellationToken) read,
  }) async {
    if (chapters.isEmpty) throw const FormatException('没有可导出的离线章节');
    final vault = books.store.vault;
    await vault.ensureLoaded();
    await books.chapterPolicy.load();
    await books.readingCleanup.load();
    final lease = books.downloadGuard.lease();
    final display = books.chapterPolicy.displayRevision;
    final cleanup = books.readingCleanup.revision;
    final active = CancellationToken();
    void check() {
      active.check();
      if (!visible() ||
          !canSavePinnedEdition(book) ||
          !books.policy.textAllowed(label) ||
          books.downloadGuard.lease() != lease ||
          books.chapterPolicy.displayRevision != display ||
          books.readingCleanup.revision != cleanup) {
        throw const ContentBlocked();
      }
    }

    final changes = [
      books.policy,
      vault,
      books.sourceRiskChanges,
      books.readingCleanup,
    ];
    final unlink = token.listen(active.cancel);
    final cancel = active.cancel;
    for (final change in changes) {
      change.addListener(cancel);
    }
    try {
      await (output ?? ProtectedBookExport()).saveGenerated(
        '${_exportFilename(book.title, label)}.${format.extension}',
        format.mime,
        cancellation: active,
        validate: check,
        write: (file) => _writePinnedText(
          file,
          book,
          chapters,
          format,
          localText,
          check,
          (chapter) => read(chapter, active),
        ),
      );
      return chapters.length;
    } finally {
      unlink();
      for (final change in changes) {
        change.removeListener(cancel);
      }
    }
  }

  Future<void> _writePinnedText(
    File file,
    Book book,
    List<BookChapter> chapters,
    BookTextExportFormat format,
    bool localText,
    void Function() check,
    Future<String> Function(BookChapter) read,
  ) async {
    final markdown = format == BookTextExportFormat.markdown;
    final textFile = localText && !markdown;
    final writer = await file.open(mode: FileMode.writeOnly);
    try {
      check();
      if (!textFile) await writer.writeString(_textHeader(book, markdown));
      for (final chapter in chapters) {
        check();
        final body = await read(chapter);
        check();
        if (textFile) {
          await writer.writeString('$body\n\n');
          continue;
        }
        final section = StringBuffer();
        _appendChapter(
          section,
          chapter.title,
          body,
          markdown: markdown,
          includesHeading: localText,
        );
        await writer.writeFrom(utf8.encode(section.toString()));
      }
      check();
      await writer.flush();
    } finally {
      await writer.close();
    }
  }

  Future<int> save(
    Book book,
    List<BookChapter> chapters,
    CancellationToken token, {
    required bool Function() visible,
    BookTextExportFormat textFormat = BookTextExportFormat.plainText,
    BookOfflineTextVersion? version,
    Map<String, String>? pinnedBase,
  }) async {
    if (book.kind == BookKind.audio ||
        (book.sourceId == 'local' &&
            await books.localDocumentFormat(book) != 'txt')) {
      throw const FormatException('此格式没有可导出的离线章节');
    }
    final changes = {
      for (final edit in version?.chapters ?? const <BookOfflineChapterEdit>[])
        edit.chapterId: edit,
    };
    if (version != null) {
      final catalogIds = chapters.map((chapter) => chapter.id).toSet();
      if (book.kind != BookKind.text ||
          (book.sourceId == 'local' && !supportsLocalTextBranches(book)) ||
          changes.isEmpty ||
          changes.length != version.chapters.length ||
          !changes.keys.every(catalogIds.contains)) {
        throw const FormatException('目录缺少选定的版本章节');
      }
      await books.readingCleanup.load();
    }
    if (pinnedBase != null &&
        (version == null ||
            chapters.any(
              (chapter) =>
                  !changes.containsKey(chapter.id) &&
                  !pinnedBase.containsKey(chapter.id),
            ))) {
      throw const FormatException('所选版本有缺少底本的章节。可下载缺章后在全书分支中补齐。');
    }
    if (book.sourceId != 'local') await books.ensureSourceRiskLoaded();
    await books.chapterPolicy.load();
    final vault = books.store.vault;
    final private = await books.store.isPrivateBook(book.id);
    final session = private ? vault.captureSession() : null;
    final lease = books.downloadGuard.lease();
    final chapterPolicyRevision = books.chapterPolicy.displayRevision;
    final cleanupRevision = books.readingCleanup.revision;
    void validateState() {
      token.check();
      if (!visible() ||
          !books.bookAllowed(book) ||
          (book.sourceId != 'local' && !books.sourceRisksReady) ||
          private != vault.isPrivate(book.id) ||
          books.downloadGuard.lease() != lease ||
          (version != null &&
              (books.readingCleanup.revision != cleanupRevision ||
                  !books.policy.textAllowed(version.label))) ||
          (book.kind == BookKind.text &&
              books.chapterPolicy.displayRevision != chapterPolicyRevision)) {
        throw const ContentBlocked();
      }
      if (session != null) vault.checkSession(session);
    }

    final name = _exportFilename(book.title, version?.label);
    validateState();
    return switch (book.kind) {
      BookKind.text => _saveText(
        book,
        chapters,
        name,
        token,
        validateState,
        textFormat,
        changes,
        pinnedBase,
      ),
      BookKind.comic => _saveImages(book, chapters, name, token, validateState),
      BookKind.audio => throw const FormatException('此格式没有可导出的离线章节'),
    };
  }

  Future<int> _saveText(
    Book book,
    List<BookChapter> chapters,
    String name,
    CancellationToken token,
    void Function() validateState,
    BookTextExportFormat format,
    Map<String, BookOfflineChapterEdit> changes,
    Map<String, String>? pinnedBase,
  ) async {
    final markdown = format == BookTextExportFormat.markdown;
    final local = book.sourceId == 'local';
    final localVersion = local && changes.isNotEmpty;
    final textFile = localVersion && !markdown;
    final buffer = StringBuffer(textFile ? '' : _textHeader(book, markdown));

    final included = <void Function()>[];
    final downloaded = await books.store.savedText(book);
    var editsIncluded = 0;
    for (final chapter in chapters) {
      validateState();
      if (isRebuiltBookChapter(chapter)) {
        if (changes.isNotEmpty) throw const FormatException('重建目录暂不支持版本导出');
        final body = await books.readText(book, chapter, token);
        _appendChapter(
          buffer,
          chapter.title,
          body,
          markdown: markdown,
          includesHeading: true,
        );
        included.add(() => books.requireBook(book, chapter));
        continue;
      }
      if (!downloaded.contains(chapter.id)) continue;
      final selected = changes[chapter.id];
      final fingerprint = selected?.proofFingerprint ?? pinnedBase?[chapter.id];
      final saved = await books.offlineText(
        book,
        chapter,
        token,
        fingerprint: local ? null : fingerprint,
      );
      final original = saved.body;
      if (original == null) continue;
      final body = changes.isEmpty
          ? books.chapterPolicy.prepare(book, chapter, original)
          : _prepareEditionText(
              book,
              chapter,
              original,
              saved.evidence,
              selected,
              fingerprint,
            );
      if (selected != null) editsIncluded++;
      if (textFile) {
        buffer.write('$body\n\n');
      } else {
        final resolved = saved.evidence?.targetChapter;
        _appendChapter(
          buffer,
          resolved != null && resolved.catalogTitle.isNotEmpty
              ? resolved.title
              : chapter.title,
          body,
          markdown: markdown,
          includesHeading: localVersion,
        );
      }
      included.add(() {
        books.requireBook(book, chapter);
        books.requireDownloadEvidence(saved.evidence);
        books.chapterPolicy.prepare(book, chapter, original);
      });
    }
    if (changes.isNotEmpty &&
        (editsIncluded != changes.length ||
            included.length != chapters.length)) {
      throw const FormatException('请先下载目录中缺少的章节，再导出完整版本');
    }
    if (included.isEmpty) throw const FormatException('没有可导出的离线章节');
    final validation = BookExportValidation(
      cancellation: token,
      validateState: validateState,
      validateContent: () {
        for (final check in included) {
          check();
        }
      },
    );
    await (output ?? ProtectedBookExport()).saveText(
      '$name.${format.extension}',
      buffer.toString(),
      cancellation: token,
      validate: validation.check,
      mime: format.mime,
    );
    return included.length;
  }

  String _prepareEditionText(
    Book book,
    BookChapter chapter,
    String original,
    BookDownloadEvidence? proof,
    BookOfflineChapterEdit? selected,
    String? fingerprint,
  ) {
    final local = book.sourceId == 'local';
    if (local &&
        fingerprint != null &&
        versionTextDigest(original) != fingerprint) {
      throw const FormatException('本地 TXT 的章节底本已变化');
    }
    final prepared = books.chapterPolicy.prepare(book, chapter, original);
    final body = books.readingCleanup.apply(book, prepared);
    books.chapterPolicy.checkPrepared(book, chapter, body);
    if (selected == null) return body;
    final wrongOrigin =
        !local &&
        (proof?.origin.id != book.id || proof?.originChapter.id != chapter.id);
    if (wrongOrigin ||
        versionTextDigest(original) != selected.sourceDigest ||
        body != selected.original) {
      throw const FormatException('分支底本已变化，请重新打开版本');
    }
    return books.chapterPolicy.checkPrepared(book, chapter, selected.modified);
  }

  Future<int> _saveImages(
    Book book,
    List<BookChapter> chapters,
    String name,
    CancellationToken token,
    void Function() validateState,
  ) async {
    final files = <ComicExportImage>[];
    final contents = <String>['${book.title} · ${book.author}'];
    final included = <BookChapter>[];
    final downloaded = await books.store.savedImages(book);
    for (final chapter in chapters) {
      validateState();
      if (!downloaded.contains(chapter.id)) continue;
      books.requireBook(book, chapter);
      final images = await books.offlineComicForExport(book, chapter, token);
      validateState();
      included.add(chapter);
      final folder = included.length.toString().padLeft(4, '0');
      contents.add('$folder  ${chapter.title}');
      for (final (index, image) in images.entries.indexed) {
        token.check();
        final extension = image.key.pathSegments.lastOrNull
            ?.toLowerCase()
            .split('.')
            .lastOrNull;
        final suffix =
            const {'png', 'jpg', 'jpeg', 'webp', 'gif'}.contains(extension)
            ? extension
            : 'img';
        files.add((
          path: '$folder/${(index + 1).toString().padLeft(4, '0')}.$suffix',
          bytes: image.value,
        ));
      }
    }
    if (included.isEmpty) throw const FormatException('没有可导出的离线漫画');
    final validation = BookExportValidation(
      cancellation: token,
      validateState: validateState,
      validateContent: () {
        for (final chapter in included) {
          books.requireBook(book, chapter);
        }
      },
    );
    final bytes = await encodeComicArchive(files, contents.join('\n'));
    validation.check();
    await (output ?? ProtectedBookExport()).saveBytes(
      '$name.zip',
      bytes,
      'application/zip',
      cancellation: token,
      validate: validation.check,
    );
    return included.length;
  }
}

String _filePart(String title) => String.fromCharCodes(title.runes.take(55));

String _exportFilename(String title, String? label) {
  final name = label == null
      ? title
      : '${_filePart(title)} - ${_filePart(label)}';
  return name.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_');
}

String _textHeader(Book book, bool markdown) => markdown
    ? '# ${_markdownHeading(book.title)}\n\n${_markdownLiteral(book.author)}\n\n'
    : '${book.title}\n${book.author}\n\n';

String formatOfflineBookText(
  Book book,
  Iterable<({String title, String text})> sections,
  BookTextExportFormat format,
) {
  final markdown = format == BookTextExportFormat.markdown;
  final buffer = StringBuffer(_textHeader(book, markdown));
  for (final section in sections) {
    _appendChapter(
      buffer,
      section.title,
      section.text,
      markdown: markdown,
      includesHeading: true,
    );
  }
  return buffer.toString();
}

void _appendChapter(
  StringBuffer buffer,
  String title,
  String body, {
  required bool markdown,
  bool includesHeading = false,
}) {
  var content = body;
  if (includesHeading) {
    final newline = body.indexOf('\n');
    final first = newline < 0 ? body : body.substring(0, newline);
    if (first.trim() == title) {
      if (!markdown) {
        buffer.write('$body\n\n');
        return;
      }
      content = newline < 0 ? '' : body.substring(newline + 1);
    }
  }
  if (markdown) {
    buffer.write(
      '## ${_markdownHeading(title)}\n\n${_markdownLiteral(content)}\n\n',
    );
  } else {
    buffer.write('$title\n\n$body\n\n');
  }
}

final _markdownMarkup = RegExp(r'[\\`*_{}\[\]()<>#!|~+=$&-]');
final _markdownList = RegExp(
  r'^([ ]{0,3}[0-9]{1,9})\.(?=[ \t]|$)',
  multiLine: true,
);
final _markdownTitleWhitespace = RegExp(r'[\r\n\t]+');

String _markdownHeading(String text) =>
    _markdownLiteral(text.replaceAll(_markdownTitleWhitespace, ' '));

// Text from a book remains literal when a Markdown viewer opens the export.
String _markdownLiteral(String text) => text
    .replaceAllMapped(_markdownMarkup, (match) => '\\${match[0]}')
    .replaceAllMapped(_markdownList, (match) => '${match[1]}\\.');

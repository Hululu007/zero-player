import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../core/network/cancellation_token.dart';
import '../../../core/persistence/app_database.dart' show isSqliteDiskFull;
import '../../../core/platform/protected_book_export.dart';
import '../../../core/platform/publish_file.dart';
import '../../supervision/application/content_policy.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../domain/book.dart';
import '../domain/book_original.dart';
import '../domain/book_text_version.dart';
import '../domain/book_work_archive.dart';
import 'book_creative_drafts.dart';
import 'book_resource_limits.dart';
import 'book_store.dart';
import 'book_vault.dart';
import 'book_work_archive_file.dart';
import 'book_work_archive_translations.dart';
import 'local_book.dart';
import 'local_book_work_file.dart';
import 'pdf_text_revision.dart';
import 'rich_book.dart';

part 'local_book_originals.dart';
part 'local_book_work_packages.dart';
part 'local_book_text_revision.dart';
part 'local_book_epub_revision.dart';
part 'local_book_pdf_revision.dart';
part 'local_book_work_archive.dart';
part 'local_book_archive_editing.dart';

typedef RemoveLinkedDocument =
    Future<bool> Function(Book, Future<void> Function(), bool);
typedef HoldLocalDocument =
    Future<Future<void> Function()?> Function(Book, File);

/// Owns local document parsing, policy checks and staged persistence.
/// Reuses the repository's work authorization without accessing source state.
final class LocalBookLibrary {
  LocalBookLibrary({
    required this.store,
    required this.documents,
    required this.policy,
    required this._bookAllowed,
    this.removeLinkedDocument,
    this.holdDocument,
  });

  final BookStore store;
  final Directory documents;
  final ContentPolicy policy;
  final bool Function(Book) _bookAllowed;
  final RemoveLinkedDocument? removeLinkedDocument;
  final HoldLocalDocument? holdDocument;

  File documentFile(Book book, String extension) =>
      File(p.join(documents.path, '${book.id}.$extension'));

  Future<String> documentFormat(Book book) async {
    if (book.sourceId != 'local') return '';
    if (const {'txt', 'epub', 'pdf'}.contains(book.documentFormat)) {
      return book.documentFormat;
    }
    // Legacy content URIs have no extension. Only inspect our own fixed paths.
    for (final extension in ['epub', 'pdf']) {
      if (await documentFile(book, extension).exists()) return extension;
    }
    return 'txt';
  }

  void _requireImportAllowed() {
    if (policy.supervision.enabled || policy.supervision.corrupted) {
      throw const ContentBlocked();
    }
  }

  Future<Book> importLocal(File file, {CancellationToken? cancellation}) async {
    final name = p.basename(file.path);
    final extension = p.extension(name).toLowerCase();
    if (!{'.txt', '.epub', '.pdf'}.contains(extension)) {
      throw const FormatException('仅支持 TXT、EPUB 和 PDF');
    }
    _requireImportAllowed();
    final bytes = await readLocalBookBytes(file, cancellation: cancellation);
    return _importLocalBytes(
      name,
      extension,
      bytes,
      cancellation: cancellation,
    );
  }

  Future<Book> _importLocalBytes(
    String name,
    String extension,
    Uint8List bytes, {
    LocalBookWorkFile? restore,
    CancellationToken? cancellation,
  }) async {
    cancellation?.check();
    _requireImportAllowed();
    if (restore != null) await store.vault.ensureLoaded();
    _checkTextSignature(extension, bytes);
    final parsed = switch (extension) {
      '.epub' => await parseEpubBookOffThread(name, bytes),
      '.pdf' => await parsePdfBook(name, bytes),
      _ => await parseTextBookOffThread(name, bytes),
    };
    if (parsed.sections.isEmpty || parsed.sections.length > 4000) {
      throw const FormatException('电子书正文为空或章节过多');
    }
    final book = Book(
      'local',
      BookKind.text,
      parsed.title,
      parsed.author,
      Uri(scheme: 'book', path: sha256.convert(bytes).toString()),
      documentFormat: extension.substring(1),
    );
    void authorize() {
      cancellation?.check();
      _requireImportAllowed();
      if (restore != null) {
        _checkWorkAccess(book);
        _checkDraftPolicy(restore.drafts);
      }
      if (!_bookAllowed(book) ||
          parsed.sections.any(
            (section) =>
                !policy.textAllowed(section.title) ||
                !policy.textAllowed(section.text),
          )) {
        throw const ContentBlocked();
      }
    }

    authorize();
    final contents = {
      for (final (index, section) in parsed.sections.indexed)
        BookChapter(section.title, book.uri.replace(fragment: '$index')):
            section.text,
    };
    await _saveLocalImport(
      book,
      contents,
      authorize,
      originalName: name,
      file: extension == '.txt'
          ? null
          : documentFile(book, extension.substring(1)),
      bytes: bytes,
      restore: restore == null
          ? null
          : (alreadyOnShelf) => _restoreWorkExtras(
              book,
              contents.keys,
              restore,
              alreadyOnShelf,
            ),
    );
    return book;
  }

  Future<void> _saveLocalImport(
    Book book,
    Map<BookChapter, String> contents,
    void Function() authorize, {
    required String originalName,
    required File? file,
    required List<int> bytes,
    Future<void> Function(bool alreadyOnShelf)? restore,
  }) async {
    Directory? staging;
    File? published;
    if (file != null && store.db.hasActiveTransaction) {
      throw const FormatException('原件文件发布须在独立事务中执行');
    }
    final private = await store.isPrivateBook(book.id);
    final session = private ? store.vault.captureSession() : null;
    if (file != null && private) throw const ContentBlocked();
    void validate() {
      authorize();
      if (private != store.vault.isPrivate(book.id)) {
        throw const ContentBlocked();
      }
      if (session != null) store.vault.checkSession(session);
    }

    validate();
    try {
      if (file != null) {
        await documents.create(recursive: true);
        staging = await documents.createTemp('.pending-');
        await File(
          p.join(staging.path, 'document'),
        ).writeAsBytes(bytes, flush: true);
      }
      await store.db.atomic(() async {
        validate();
        store.db.beforeCommit(validate);
        final alreadyOnShelf =
            restore != null && await store.entry(book) != null;
        await store.saveTexts(book, contents);
        await store.saveBook(
          book,
          chapters: contents.keys.toList(),
          favorite: true,
        );
        await _retainOriginal(book, originalName, bytes);
        await restore?.call(alreadyOnShelf);
        if (file != null) {
          validate();
          if (await file.exists()) {
            if (sha256.convert(await file.readAsBytes()).toString() !=
                book.uri.path) {
              throw const FormatException('已托管原件摘要冲突');
            }
          } else {
            await publishFile(File(p.join(staging!.path, 'document')), file);
            published = file;
          }
        }
      }, tables: {'app_meta'});
    } catch (_) {
      if (published != null && await published!.exists()) {
        await published!.delete();
      }
      rethrow;
    } finally {
      if (staging != null) {
        try {
          final pending = File(p.join(staging.path, 'document'));
          if (await pending.exists()) await pending.delete();
          await staging.delete();
        } on FileSystemException {
          // A failed cleanup must not mask the outcome of the import.
        }
      }
    }
  }

  Future<void> removeLocalBook(
    Book book, {
    Future<void> Function()? removeRecord,
    bool clearOffline = true,
  }) async {
    final remove =
        removeRecord ?? () => store.deleteBook(book, clearOffline: true);
    if (await removeLinkedDocument?.call(book, remove, clearOffline) == true) {
      return;
    }
    await store.db.atomic(() async {
      await remove();
      if (!clearOffline) return;
      for (final extension in ['epub', 'pdf']) {
        final file = documentFile(book, extension);
        if (await file.exists()) await file.delete();
      }
    }, tables: {'app_meta'});
  }
}

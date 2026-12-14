import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/data/book_offline_export.dart';
import 'package:zero_player/features/books/data/book_work_archive_file.dart';
import 'package:zero_player/features/books/data/local_book_library.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_original.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';

import '../../test_support/mobile_app_fixture.dart';

const _quote = '远山😀';
const _unchanged = '仍照原文。';
const _sourceName = '山路.TXT';
const _workName = '山路分支';
const _first = '旧版灯号';
const _second = '新版灯号';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'a local TXT edition retains original bytes, exact versions, and locked facts',
    _roundTrip,
    skip: !Platform.isWindows,
  );
}

Future<void> _roundTrip() async {
  final source = MobileAppFixture();
  final target = MobileAppFixture();
  await source.initialize();
  addTearDown(source.dispose);
  final token = CancellationToken();
  final original = File('${source.directory.path}/$_sourceName');
  // Extra line endings enlarge the retained source without adding chapters.
  final raw = [
    0xef,
    0xbb,
    0xbf,
    ...utf8.encode(
      '第一章\r\n先看$_quote。\r\n再看$_quote。\r\n第二章\r\n$_unchanged${'\r\n' * 20000}',
    ),
  ];
  await original.writeAsBytes(raw);
  final books = source.services.books;
  final book = await books.importLocal(original);
  final chapters = (await books.store.entry(book))!.chapters;
  final variants = BookChapterVariants(books, book, chapters.first);
  final work = await _edit(variants, token);
  await _verifyLive(variants, work, source.directory, token);
  final archived = File('${source.directory.path}/山路.zpwork');
  await variants.backupWorkBranch(
    work,
    token,
    visible: () => true,
    includeAllBranches: true,
    output: _saveAt(archived),
  );
  final digest = sha256.convert(raw);
  expect(await sha256.bind(original.openRead()).first, digest);
  await original.delete();
  await source.services.close();
  await target.initialize();
  addTearDown(target.dispose);

  final library = target.services.books.localBooks;
  final preview = await library.previewArchive(archived, token);
  expect(preview.original?.filename, _sourceName);
  expect(preview.original?.digest, digest.toString());
  expect(preview.alreadyInLibrary, isFalse);
  await _rejectDamage(archived, target, preview, token);
  await _rejectDifferentOriginal(archived, target, token);
  await _rejectDiskFull(target, preview, token);
  final restored = await library.restoreArchive(preview, token);
  final duplicate = await library.previewArchive(archived, token);
  expect(duplicate.alreadyInLibrary, isTrue);
  expect((await library.restoreArchive(duplicate, token)).id, restored.id);
  await _verifyRestored(target, restored, token, digest);
}

Future<void> _verifyLive(
  BookChapterVariants variants,
  BookWorkBranch work,
  Directory root,
  CancellationToken token,
) async {
  final head = (await variants.workHistory(work.id, token)).first;
  final edition = await variants.workEdition(work.id, head.id, token);
  final reading = BookWorkReading.fromWork(
    variants: variants,
    branch: work,
    revision: head,
    edition: edition,
  );
  final path = File('${root.path}/选定版本.txt');
  expect(
    await reading.exportPinned(
      BookTextExportFormat.plainText,
      token,
      visible: () => true,
      output: _saveAt(path),
    ),
    2,
  );
  expect(
    await path.readAsString(),
    '第一章\n先看$_quote。\n再看$_second。\n\n第二章\n$_unchanged\n\n',
  );
}

Future<BookWorkBranch> _edit(
  BookChapterVariants variants,
  CancellationToken token,
) async {
  final reader = BookReadingSnapshotReader(variants.books);
  final book = variants.book;
  final chapter = variants.chapter;
  await expectLater(reader.read(book, chapter, token), throwsFormatException);
  await expectLater(
    reader.readLocal(book, chapter, token),
    throwsFormatException,
  );
  final snapshot = await reader.readBranch(book, chapter, token);
  final start = snapshot.body.lastIndexOf(_quote);
  expect(start, greaterThan(snapshot.body.indexOf(_quote)));
  final end = start + _quote.length;
  expect(() => snapshot.anchor(start, end - 1), throwsFormatException);
  final anchor = snapshot.anchor(start, end);
  final first = await variants.adopt(
    anchor: anchor,
    start: start,
    end: end,
    name: '灯号',
    text: _first,
    token: token,
  );
  final noteRevision = first.revisions.single;
  await variants.saveStoryEntry(
    branchId: first.id,
    revision: noteRevision,
    token: token,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '灯号',
      property: '规则',
      content: '两次闪光表示集合。',
      checked: true,
    ),
  );
  final note = (await variants.storyEntries(
    branchId: first.id,
    revision: noteRevision,
    token: token,
  )).single;
  await variants.lockStoryEntry(
    branchId: first.id,
    revision: noteRevision,
    id: note.id,
    locked: true,
    expected: note.digest,
    token: token,
  );
  final work = await variants.addChapterToWorkBranch(
    chapterBranchId: first.id,
    chapterRevision: noteRevision,
    newName: _workName,
    token: token,
  );
  final second = await variants.adopt(
    anchor: anchor,
    start: start,
    end: end,
    name: first.name,
    text: _second,
    branchId: first.id,
    expectedHead: noteRevision,
    token: token,
  );
  return variants.addChapterToWorkBranch(
    chapterBranchId: second.id,
    chapterRevision: second.revisions.last,
    existing: work,
    token: token,
  );
}

Future<void> _rejectDamage(
  File file,
  MobileAppFixture target,
  ArchivedBookWorkPreview preview,
  CancellationToken token,
) async {
  final bytes = await file.readAsBytes();
  final extra = bytes.last ^ 1;
  await file.writeAsBytes([...bytes.take(bytes.length - 1), extra]);
  final books = target.services.books;
  await expectLater(
    books.localBooks.restoreArchive(preview, token),
    throwsFormatException,
  );
  expect(await books.store.entry(preview.book), isNull);
  await file.writeAsBytes(bytes);
}

Future<void> _rejectDifferentOriginal(
  File file,
  MobileAppFixture target,
  CancellationToken token,
) async {
  final mismatched = File('${target.directory.path}/错配.zpwork');
  final bytes = Uint8List.fromList(
    utf8.encode('第一章\n另一份作品。\n第二章\n$_unchanged'),
  );
  await BookWorkArchiveReader.open(file, token, (reader) async {
    await BookWorkArchiveWriter.write(
      mismatched,
      token.check,
      (writer) async {
        for (final digest in reader.references) {
          expect(await writer.store(await reader.text(digest)), digest);
        }
        return reader.work;
      },
      original: (
        identity: BookOriginal(
          filename: _sourceName,
          extension: '.TXT',
          format: 'txt',
          digest: sha256.convert(bytes).toString(),
          bytes: bytes.length,
        ),
        bytes: bytes,
      ),
    );
  });
  await expectLater(
    target.services.books.localBooks.previewArchive(mismatched, token),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('章节底本与 TXT 原件不一致'),
      ),
    ),
  );
}

Future<void> _rejectDiskFull(
  MobileAppFixture target,
  ArchivedBookWorkPreview preview,
  CancellationToken token,
) async {
  final books = target.services.books;
  final db = books.store.db;
  final limit = (await db.rows(
    'PRAGMA max_page_count',
  )).single['max_page_count'];
  final allocated =
      (await db.rows('PRAGMA page_count')).single['page_count'] as int;
  final temporaryLimit = allocated + 8;
  final applied = await db.rows('PRAGMA max_page_count = $temporaryLimit');
  expect(applied.single['max_page_count'], temporaryLimit);
  try {
    await expectLater(
      books.localBooks.restoreArchive(preview, token),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          startsWith('磁盘空间不足'),
        ),
      ),
    );
    expect(await books.store.entry(preview.book), isNull);
    expect(await books.store.savedText(preview.book), isEmpty);
    expect(
      (await books.localBooks.originalStatus(preview.book)).original,
      isNull,
    );
  } finally {
    await db.rows('PRAGMA max_page_count = $limit');
  }
}

Future<void> _verifyRestored(
  MobileAppFixture target,
  Book book,
  CancellationToken token,
  Digest digest,
) async {
  final books = target.services.books;
  final library = books.localBooks;
  final work = await library.archivedWork(book, token.check);
  expect(work.history.first.notes.single.locked, isTrue);
  expect(work.history.length, 2);
  for (final (version, text) in [_quote, _first, _second].indexed) {
    final reading = BookWorkReading.fromArchive(
      books: books,
      book: book,
      work: work,
      branch: work.primary,
      version: version,
    );
    expect(
      (await reading.read(reading.chapters.first, token)).body,
      '第一章\n先看$_quote。\n再看$text。',
    );
    expect(
      (await reading.read(reading.chapters.last, token)).body,
      '第二章\n$_unchanged',
    );
    if (version != 1) continue;
    final exported = File('${target.directory.path}/版本一.txt');
    expect(
      await reading.exportPinned(
        BookTextExportFormat.plainText,
        token,
        visible: () => true,
        output: _saveAt(exported),
      ),
      2,
    );
    final reopened = await books.importLocal(exported);
    final chapters = (await books.store.entry(reopened))!.chapters;
    expect(chapters.map((chapter) => chapter.title), ['第一章', '第二章']);
    expect(
      await books.store.text(reopened, chapters.first),
      contains('再看$_first。'),
    );
    expect(await books.store.text(reopened, chapters.last), '第二章\n$_unchanged');
  }
  final file = File('${target.directory.path}/另存.TXT');
  await library.exportOriginal(book, token, output: _saveAt(file));
  expect(await sha256.bind(file.openRead()).first, digest);
  final repacked = File('${target.directory.path}/再备份.zpwork');
  await library.backupRecoveredArchive(
    book,
    token,
    visible: () => true,
    output: _saveAt(repacked),
  );
  final preview = await library.previewArchive(repacked, token);
  expect(preview.original?.digest, digest.toString());
  expect(jsonEncode(preview.work.toJson()), jsonEncode(work.toJson()));
}

ProtectedBookExport _saveAt(File file) => ProtectedBookExport(
  android: false,
  chooseLocation: (_) async => file.path,
  temporaryDirectory: () async => file.parent,
);

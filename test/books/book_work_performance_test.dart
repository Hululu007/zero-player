import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/application/book_work_stage.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_work_archive_file.dart';
import 'package:zero_player/features/books/data/local_book_library.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';

import '../../test_support/book_fixture_source.dart';
import '../../test_support/book_work_deep_branch_fixture.dart';

part 'book_work_deep_history_cases.dart';

const _chapterCount = 10000;
const _emptyCount = 100;
const _changeCount = 20;
const _jumpCount = 120;
const _measure = bool.fromEnvironment('RUN_BOOK_WORK_PERFORMANCE');
const _measureDeepHistory = bool.fromEnvironment('RUN_BOOK_WORK_DEEP_HISTORY');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const export = String.fromEnvironment('BOOK_WORK_PERFORMANCE_FIXTURE');
  test(
    '10,000 downloaded chapters share immutable bytes across production branches',
    () => measureProductionBookBranches(
      Directory.systemTemp,
      saveFixture: export.isEmpty ? null : File(export),
    ),
    skip: !_measure,
    timeout: const Timeout(Duration(minutes: 12)),
  );
  test(
    '12-chapter writing materials keep their scope after 144 adopted drafts',
    _verifyDeepWorkHistory,
    skip: !_measureDeepHistory,
    timeout: const Timeout(Duration(minutes: 12)),
  );
}

Future<void> measureProductionBookBranches(
  Directory scratch, {
  File? downloadedFixture,
  File? saveFixture,
}) async {
  final root = await scratch.createTemp('zero-work-performance-');
  final file = File('${root.path}/library.sqlite');
  final prepared = Stopwatch()..start();
  if (downloadedFixture != null) await downloadedFixture.copy(file.path);
  final services = AppServices.scoped(root, AppDatabase(file));
  final beforeCounterMode = PerformanceCounters.enabled;
  addTearDown(() async {
    PerformanceCounters.enabled = beforeCounterMode;
    PerformanceCounters.reset();
    await services.close();
    await root.delete(recursive: true);
  });
  PerformanceCounters.enabled = true;
  final (book, chapters) = await _prepareLibrary(
    services,
    downloaded: downloadedFixture != null,
  );
  prepared.stop();
  final persisted = await services.books.store.entry(book);
  expect(persisted!.chapters, hasLength(_chapterCount));
  final originalBytes = await _fileBytes(file, services.db);
  if (saveFixture != null) await file.copy(saveFixture.path);
  debugPrintSynchronously('Book work benchmark: downloaded library ready');
  final first = BookChapterVariants(services.books, book, chapters.first);
  final token = CancellationToken();
  final creating = Stopwatch()..start();
  final branches = [
    for (var index = 0; index < _emptyCount; index++)
      await first.createWorkBranch('分支 ${index + 1}', token),
  ];
  creating.stop();
  expect(branches.every((branch) => branch.head == null), isTrue);
  expect(await _bodyRecords(services.db, book, 'text'), 0);
  expect(await _bodyRecords(services.db, book, 'base'), 0);
  expect(await _bodyRecords(services.db, book, 'catalog'), 0);
  final emptyBytes = await _fileBytes(file, services.db);

  final editing = Stopwatch()..start();
  final modified = await _appendChanges(
    services,
    book,
    chapters,
    branches.last,
    token,
  );
  editing.stop();
  final patchBlocks = await _bodyRecords(services.db, book, 'text');
  expect(patchBlocks, _changeCount);
  final copiedBases = await _bodyRecords(
    services.db,
    book,
    'base',
    textOnly: true,
  );
  expect(copiedBases, 0);
  final catalogs = await _bodyRecords(services.db, book, 'catalog');
  expect(catalogs, 1);
  final editedBytes = await _fileBytes(file, services.db);

  PerformanceCounters.reset();
  final opens = Stopwatch()..start();
  final reading = await _openEdition(first, modified, token);
  opens.stop();
  final times = await _jump(reading, token);
  final counters = PerformanceCounters.snapshot();
  expect(counters['network.started'] ?? 0, 0);
  final peakReadRss = ProcessInfo.maxRss;
  debugPrintSynchronously('Book work benchmark: branch reads completed');
  final archive = await _measureArchive(root, first, modified, token);
  debugPrint(
    jsonEncode({
      'chapters': _chapterCount,
      'bodyUtf8BytesPerChapter': utf8.encode(_body).length,
      'emptyBranches': _emptyCount,
      'editedChapters': _changeCount,
      'patchBlocks': patchBlocks,
      'copiedBaseBodies': copiedBases,
      'sharedCatalogRecords': catalogs,
      'databaseBytesBeforeBranches': originalBytes,
      'databaseBytesAfterEmptyBranches': emptyBytes,
      'databaseBytesAfterEdits': editedBytes,
      'usedDownloadedFixture': downloadedFixture != null,
      'seedMs': prepared.elapsedMilliseconds,
      'createBranchesMs': creating.elapsedMilliseconds,
      'adoptEditsMs': editing.elapsedMilliseconds,
      'openBranchAndReadLastPatchMs': opens.elapsedMicroseconds / 1000,
      'randomAccessSamples': times.length,
      'warmRandomAccessP95Ms': times[(times.length * .95).ceil() - 1] / 1000,
      'peakProcessRssBytes': peakReadRss,
      'readCounters': counters,
      'archive': archive,
    }),
  );
}

Future<BookWorkReading> _openEdition(
  BookChapterVariants first,
  BookWorkBranch modified,
  CancellationToken token,
) async {
  final work = await first.workEdition(modified.id, modified.head!, token);
  final last = work.changed.last.chapter;
  final reading = BookWorkReading.fromWork(
    variants: first,
    branch: modified,
    revision: (
      id: modified.head!,
      number: modified.count,
      chapterId: last.id,
      restoredFrom: null,
    ),
    edition: work,
  );
  final recent = await reading.read(last, token);
  expect(recent.body, startsWith('分支场景 $_changeCount'));
  return reading;
}

Future<Map<String, Object?>> _measureArchive(
  Directory root,
  BookChapterVariants variants,
  BookWorkBranch branch,
  CancellationToken token,
) async {
  PerformanceCounters.reset();
  final file = File('${root.path}/all-branches.zpwork');
  final export = Stopwatch()..start();
  await _writeArchive(root, variants, branch, token, file);
  export.stop();
  await BookWorkArchiveReader.open(file, token, (reader) async {
    final work = reader.work;
    expect(work.chapters, hasLength(_chapterCount));
    expect(work.branches, hasLength(_emptyCount));
    expect(work.historyCount, _changeCount);
    expect(
      work.additionalBranches.every(
        (item) => identical(item.chapters, work.chapters),
      ),
      isTrue,
    );
    expect(reader.references, hasLength(_changeCount + 1));
  });
  final otherRoot = await root.createTemp('restored-library-');
  final recovered = AppServices.scoped(
    otherRoot,
    AppDatabase(File('${otherRoot.path}/library.sqlite')),
  );
  final restore = Stopwatch();
  try {
    await recovered.settings.load();
    await recovered.supervision.load();
    final library = recovered.books.localBooks;
    restore.start();
    final preview = await library.previewArchive(file, token);
    final book = await library.restoreArchive(preview, token);
    restore.stop();
    final work = await library.archivedWork(book, () {});
    expect(work.branches, hasLength(_emptyCount));
    expect(
      (await recovered.books.store.entry(book))!.chapters,
      hasLength(_chapterCount),
    );
    expect(
      await library.archivedText(book, work, work.history.last.modified, () {}),
      startsWith('分支场景 $_changeCount'),
    );
  } finally {
    await recovered.close();
  }
  final remoteRequests = PerformanceCounters.snapshot()['network.started'] ?? 0;
  expect(remoteRequests, 0);
  return {
    'bytes': await file.length(),
    'branches': _emptyCount,
    'distinctBodyBlocks': _changeCount + 1,
    'exportMs': export.elapsedMilliseconds,
    'previewAndRestoreMs': restore.elapsedMilliseconds,
    'peakProcessRssBytes': ProcessInfo.maxRss,
    'schedulerRequests': remoteRequests,
  };
}

Future<void> _writeArchive(
  Directory root,
  BookChapterVariants variants,
  BookWorkBranch branch,
  CancellationToken token,
  File output,
) async {
  const channel = MethodChannel('test/long-work-archive');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    switch (call.method) {
      case 'chooseProtectedBookExport':
        return true;
      case 'writeProtectedBookExport':
        await File((call.arguments as Map)['path'] as String).copy(output.path);
        return null;
      case 'finishProtectedBookExport':
        return (call.arguments as Map)['commit'] == true;
    }
    throw MissingPluginException(call.method);
  });
  try {
    await variants.backupWorkBranch(
      branch,
      token,
      visible: () => true,
      includeAllBranches: true,
      output: ProtectedBookExport(
        android: true,
        channel: channel,
        temporaryDirectory: () async => root,
      ),
    );
  } finally {
    messenger.setMockMethodCallHandler(channel, null);
  }
}

final _body = '底本场景\n\n${List.filled(100, '合成的离线段落读写记录。').join()}';

Future<(Book, List<BookChapter>)> _prepareLibrary(
  AppServices services, {
  required bool downloaded,
}) async {
  await services.settings.load();
  await services.supervision.load();
  final books = services.books;
  final source = bookFixtureSource('long-novel.example');
  final book = Book(
    source.id,
    BookKind.text,
    '万章合成样书',
    '夹具作者',
    source.endpoint.resolve('/novel'),
  );
  if (downloaded) {
    final entry = await books.store.entry(book);
    expect(entry, isNotNull);
    return (book, entry!.chapters);
  }
  await books.importSources([source]);
  await books.saveSource(source, {'enabled': true});
  final chapters = [
    for (var index = 0; index < _chapterCount; index++)
      BookChapter(
        '第 ${index + 1} 章',
        source.endpoint.resolve('/chapters/$index'),
      ),
  ];
  await books.store.saveBook(book, chapters: chapters, favorite: true);
  final reference = await books.downloadGuard.capture(
    book,
    chapters.first,
    book,
    chapters.first,
  );
  final lease = books.downloadGuard.lease();
  await services.db.atomic(() async {
    for (final chapter in chapters) {
      final evidence = BookDownloadEvidence(
        target: book,
        targetChapter: chapter,
        targetFingerprint: reference.targetFingerprint,
        targetEpoch: reference.targetEpoch,
        origin: book,
        originChapter: chapter,
        originFingerprint: reference.originFingerprint,
        originEpoch: reference.originEpoch,
      );
      await books.store.saveProvenText(
        book,
        chapter,
        _body,
        evidence,
        () => books.downloadGuard.validate(evidence, expected: lease),
      );
    }
  }, tables: {'app_meta'});
  return (book, chapters);
}

Future<BookWorkBranch> _appendChanges(
  AppServices services,
  Book book,
  List<BookChapter> chapters,
  BookWorkBranch branch,
  CancellationToken token,
) async {
  final books = services.books;
  final reader = BookReadingSnapshotReader(books);
  var current = branch;
  for (var index = 1; index <= _changeCount; index++) {
    final chapter = chapters[index * chapters.length ~/ _changeCount - 1];
    final snapshot = await reader.readLocal(book, chapter, token);
    final selected = snapshot.anchor(0, '底本场景'.length);
    final helper = BookChapterVariants(books, book, chapter);
    final local = await helper.adopt(
      anchor: selected,
      start: 0,
      end: '底本场景'.length,
      name: '章节试写',
      text: '分支场景 $index',
      token: token,
    );
    current = await helper.addChapterToWorkBranch(
      chapterBranchId: local.id,
      chapterRevision: local.revisions.single,
      token: token,
      existing: current,
    );
  }
  return current;
}

Future<List<int>> _jump(
  BookWorkReading reading,
  CancellationToken token,
) async {
  final random = Random(20261127);
  final chapters = reading.chapters;
  final times = <int>[];
  for (var index = 0; index < _jumpCount; index++) {
    final chapter = chapters[random.nextInt(chapters.length)];
    final read = Stopwatch()..start();
    final snapshot = await reading.read(chapter, token);
    times.add(read.elapsedMicroseconds);
    expect(snapshot.body, snapshot.adopted ? startsWith('分支场景 ') : _body);
  }
  return times..sort();
}

Future<int> _bodyRecords(
  AppDatabase db,
  Book book,
  String kind, {
  bool textOnly = false,
}) async {
  final key = switch (kind) {
    'text' => 'books_variants:${book.id}:text:*',
    'catalog' => 'books_variants:${book.id}:work:catalog:*',
    _ => 'books_variants:${book.id}:*:base:*',
  };
  final rows = await db.rows(
    "SELECT count(*) AS amount FROM app_meta WHERE key GLOB ? AND (?=0 OR json_type(value)='text')",
    [key, if (textOnly) 1 else 0],
  );
  return rows.single['amount'] as int;
}

Future<int> _fileBytes(File db, AppDatabase database) async {
  await database.rows('PRAGMA wal_checkpoint(TRUNCATE)');
  return db.length();
}

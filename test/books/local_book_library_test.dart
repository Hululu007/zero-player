import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/data/book_creative_drafts.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/data/local_book_library.dart';
import 'package:zero_player/features/books/data/local_book.dart';
import 'package:zero_player/features/books/domain/book_original.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/settings/data/backup_service.dart';
import 'package:zero_player/features/settings/application/settings_controller.dart';
import 'package:zero_player/features/supervision/application/content_policy.dart';
import 'package:zero_player/features/supervision/application/supervision_controller.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/local_book_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _importTests();
  _authorizationTest();
  _originalTests();
  _originalLockExportTest();
  _workPackageTests();
  test(
    'TXT revision reopens with the second matching selection changed',
    _checkTextRevision,
  );
}

Future<void> _checkTextRevision() async {
  final fixture = await _Fixture.create();
  const quote = 'Twin😊';
  const raw = '第一章\r\nA $quote\r\nB $quote tail\r\n第二章\r\n未改章节。\r\n';
  final source = await File('${fixture.root.path}/样书.TXT').writeAsString(raw);
  final before = await sha256.bind(source.openRead()).first;
  final book = await fixture.library.importLocal(source);
  final chapters = (await fixture.store.entry(book))!.chapters;
  final chapter = chapters.first;
  final expected = (await fixture.store.text(book, chapter))!;
  final start = expected.lastIndexOf(quote);
  final target = File('${fixture.root.path}/修改版.TXT');
  Future<void> export(ProtectedBookExport output) =>
      fixture.library.exportTextRevision(
        book: book,
        chapter: chapter,
        expectedBody: expected,
        quote: quote,
        start: start,
        end: start + quote.length,
        replacement: 'Revision😊',
        token: CancellationToken(),
        check: () {},
        output: output,
      );
  await expectLater(
    export(
      ProtectedBookExport(
        android: false,
        chooseLocation: (_) async => target.path,
        temporaryDirectory: () async => throw const FileSystemException(
          'Space exhausted',
          '',
          OSError('disk full', 112),
        ),
      ),
    ),
    throwsA(isA<FileSystemException>()),
  );
  expect(await target.exists(), isFalse);
  await export(
    ProtectedBookExport(
      android: false,
      chooseLocation: (name) async {
        expect(name, '样书 - 修改版.TXT');
        return target.path;
      },
      temporaryDirectory: () async => fixture.root,
    ),
  );
  final bytes = await target.readAsBytes();
  final plain = utf8.decode(bytes);
  expect(plain, '第一章\nA Twin😊\nB Revision😊 tail\n\n第二章\n未改章节。\n');
  final reopened = await parseTextBookOffThread(target.path, bytes);
  expect(
    reopened.sections.map((section) => section.title),
    chapters.map((item) => item.title),
  );
  expect(
    reopened.sections.last.text,
    await fixture.store.text(book, chapters.last),
  );
  expect(await sha256.bind(source.openRead()).first, before);
}

void _workPackageTests() {
  test(
    'work archive restores TXT when the original has been removed',
    () async {
      await _workPackageRoundTrip('TXT', [
        0xef,
        0xbb,
        0xbf,
        ...utf8.encode('第一章\r\n合成正文'),
      ]);
    },
  );
  test('work archive restores an independently reopenable EPUB', () async {
    await _workPackageRoundTrip('epub', sampleEpub());
  });
}

Future<void> _workPackageRoundTrip(String extension, List<int> bytes) async {
  final source = await _Fixture.create();
  final target = await _Fixture.create();
  final token = CancellationToken();
  final input = await File(
    '${source.root.path}/原件.$extension',
  ).writeAsBytes(bytes);
  final book = await source.library.importLocal(input);
  final chapter = (await source.store.entry(book))!.chapters.first;
  await source.store.saveReadingPosition(book, chapter, .42, 2);
  final drafts = _packageDraft(source, book);
  await drafts.open(createCopy: true);
  await drafts.save('创意复制后的改写。', expected: '原选区。');
  final package = File('${source.root.path}/saved.zpwork');
  await source.library.backupWork(
    book,
    token,
    output: ProtectedBookExport(
      android: false,
      chooseLocation: (name) async {
        expect(name, '原件.zpwork');
        return package.path;
      },
      temporaryDirectory: () async => source.root,
    ),
  );
  await input.delete();
  final archive = await package.readAsBytes();
  archive[archive.length - 1] ^= 1;
  final corrupt = await File(
    '${source.root.path}/damaged.zpwork',
  ).writeAsBytes(archive);
  await expectLater(
    target.library.previewWork(corrupt, token),
    throwsFormatException,
  );
  expect(await target.store.shelf(), isEmpty);

  final work = await target.library.previewWork(package, token);
  expect(work.creativeCopies, 1);
  expect(work.alreadyInLibrary, isFalse);
  expect(work.original.digest, sha256.convert(bytes).toString());
  expect(work.original.filename, '原件.$extension');
  expect(await target.store.shelf(), isEmpty);
  final restored = await target.library.restoreWork(work, token);
  expect(restored.id, book.id);
  final restoredEntry = (await target.store.entry(restored))!;
  expect(restoredEntry.last, chapter.id);
  expect(restoredEntry.position, .42);
  expect(await _packageDraft(target, restored).open(), '创意复制后的改写。');
  final saved = File('${target.root.path}/independent.$extension');
  await target.library.exportOriginal(
    restored,
    token,
    output: ProtectedBookExport(
      android: false,
      chooseLocation: (_) async => saved.path,
      temporaryDirectory: () async => target.root,
    ),
  );
  expect(await saved.readAsBytes(), bytes);
  final duplicate = await target.library.previewWork(package, token);
  expect(duplicate.alreadyInLibrary, isTrue);
  await target.store.saveReadingPosition(restored, chapter, .91, 3);
  await target.library.restoreWork(duplicate, token);
  expect((await target.store.entry(restored))!.position, .91);
  expect(await target.store.shelf(), hasLength(1));

  final edited = _packageDraft(target, restored);
  await edited.save('目标书架继续编辑。', expected: '创意复制后的改写。');
  await expectLater(
    target.library.restoreWork(duplicate, token),
    throwsFormatException,
  );
  expect(await edited.open(), '目标书架继续编辑。');
  expect((await target.store.entry(restored))!.position, .91);
  expect(
    (await target.library.originalStatus(restored)).original!.digest,
    work.original.digest,
  );
}

BookCreativeDrafts _packageDraft(_Fixture fixture, Book book) =>
    BookCreativeDrafts(
      store: fixture.store,
      book: book,
      selection: VersionChapter(
        baseId: book.id,
        chapterId: 'one',
        revision: 'initial',
        displayPolicyVersion: 'test',
        paragraphs: [const VersionParagraph('one', '原选区。')],
      ).anchor('one', 0, 4),
      check: (_) {},
      validateSource: () async {},
    );

void _importTests() {
  test('TXT imports without app services and keeps content identity', () async {
    final fixture = await _Fixture.create();
    final first = await fixture.library.importLocal(
      await File('${fixture.root.path}/first.txt').writeAsString('第一章\n普通正文'),
    );
    final second = await fixture.library.importLocal(
      await File('${fixture.root.path}/renamed.txt').writeAsString('第一章\n普通正文'),
    );
    expect(first.id, second.id);
    final entry = await fixture.store.entry(second);
    expect(entry!.favorite, isTrue);
    expect(
      await fixture.store.text(second, entry.chapters.single),
      contains('普通正文'),
    );
    expect(await fixture.library.documents.exists(), isFalse);
    final status = await fixture.library.originalStatus(first);
    expect(status.state, BookOriginalState.available);
    expect(status.original!.filename, 'first.txt');
  });

  test(
    'EPUB owns its document, cleans staging and removes local data',
    () async {
      final fixture = await _Fixture.create();
      final bytes = sampleEpub();
      final input = await File(
        '${fixture.root.path}/sample.epub',
      ).writeAsBytes(bytes);
      final book = await fixture.library.importLocal(input);
      final document = fixture.library.documentFile(book, 'epub');
      expect(await document.readAsBytes(), bytes);
      expect(
        await fixture.library.documents
            .list()
            .map((file) => file.path)
            .toList(),
        [document.path],
      );
      await fixture.library.removeLocalBook(book);
      expect(await fixture.store.entry(book), isNull);
      expect(await fixture.store.savedText(book), isEmpty);
      expect(await document.exists(), isFalse);
      expect(await input.exists(), isTrue);
    },
  );

  test(
    'content filtering remains enforced with an accepting work predicate',
    () async {
      final fixture = await _Fixture.create();
      final file = await File(
        '${fixture.root.path}/sample.txt',
      ).writeAsString('第一章\n含有色情标记的测试正文');
      await expectLater(
        fixture.library.importLocal(file),
        throwsA(isA<ContentBlocked>()),
      );
      expect(await fixture.store.shelf(), isEmpty);
    },
  );
}

void _originalTests() {
  _encodingRoundtrips();
  _legacyOriginalTest();
  _privateOriginalTest();
  _originalExportTests();
  _originalIntegrityTests();
  _nonTextOriginalTests();
  _originalCommitTests();
}

void _originalCommitTests() {
  test(
    'TXT authorization revoked before outer commit rolls back original',
    () async {
      final fixture = await _Fixture.create();
      final source = await File(
        '${fixture.root.path}/source.txt',
      ).writeAsString('普通正文');
      var allowed = true;
      fixture.library = LocalBookLibrary(
        store: fixture.store,
        documents: fixture.library.documents,
        policy: fixture.policy,
        bookAllowed: (_) => allowed,
      );
      await expectLater(
        fixture.db.atomic(() async {
          fixture.db.beforeCommit(() => allowed = false);
          await fixture.library.importLocal(source);
        }),
        throwsA(isA<ContentBlocked>()),
      );
      expect(await fixture.store.shelf(), isEmpty);
      expect(
        await fixture.db.rows(
          "SELECT key FROM app_meta WHERE key GLOB 'books_original:*'",
        ),
        isEmpty,
      );
    },
  );
  test(
    'non-TXT publication refuses outer transactions before writing files',
    () async {
      final fixture = await _Fixture.create();
      final source = await File(
        '${fixture.root.path}/source.epub',
      ).writeAsBytes(sampleEpub());
      await expectLater(
        fixture.db.atomic(() => fixture.library.importLocal(source)),
        throwsFormatException,
      );
      expect(await fixture.library.documents.exists(), isFalse);
      expect(await fixture.store.shelf(), isEmpty);
    },
  );
}

void _nonTextOriginalTests() {
  test(
    'EPUB original status detects replacement and preserves managed file',
    () async {
      final fixture = await _Fixture.create();
      final input = await File(
        '${fixture.root.path}/book.epub',
      ).writeAsBytes(sampleEpub());
      final book = await fixture.library.importLocal(input);
      final document = fixture.library.documentFile(book, 'epub');
      await document.writeAsString('damaged source');
      expect(
        (await fixture.library.originalStatus(book)).state,
        BookOriginalState.corrupt,
      );
      await expectLater(
        fixture.library.replenishOriginal(book, input),
        throwsFormatException,
      );
      expect(await document.readAsString(), 'damaged source');
    },
  );
  test('non-TXT import refuses an existing private book', () async {
    final fixture = await _Fixture.create();
    final input = await File(
      '${fixture.root.path}/book.epub',
    ).writeAsBytes(sampleEpub());
    final book = await fixture.library.importLocal(input);
    await fixture.store.vault.create('secret-123');
    await fixture.store.moveToVault(book);
    await expectLater(
      fixture.library.importLocal(input),
      throwsA(isA<ContentBlocked>()),
    );
  });
  test(
    'non-TXT replenish refuses migration into private space while queued',
    () async {
      final fixture = await _Fixture.create();
      final input = await File(
        '${fixture.root.path}/book.epub',
      ).writeAsBytes(sampleEpub());
      final book = await fixture.library.importLocal(input);
      await fixture.db.write('DELETE FROM app_meta WHERE key=?', [
        'books_original:${book.id}',
      ]);
      await fixture.library.documentFile(book, 'epub').delete();
      await fixture.store.vault.create('secret-123');
      final entered = Completer<void>();
      final migrate = Completer<void>();
      final checked = Completer<void>();
      final hold = fixture.db.atomic(() async {
        entered.complete();
        await migrate.future;
        await fixture.store.moveToVault(book);
      });
      addTearDown(() async {
        if (!migrate.isCompleted) migrate.complete();
        await hold;
      });
      await entered.future;
      fixture.library = LocalBookLibrary(
        store: fixture.store,
        documents: fixture.library.documents,
        policy: fixture.policy,
        bookAllowed: (_) {
          if (!checked.isCompleted) checked.complete();
          return true;
        },
      );
      final restoring = expectLater(
        fixture.library.replenishOriginal(book, input),
        throwsA(isA<ContentBlocked>()),
      );
      await checked.future;
      migrate.complete();
      await hold;
      await restoring;
      expect(
        await fixture.library.documentFile(book, 'epub').exists(),
        isFalse,
      );
      expect(
        await fixture.store.readBookValue(book, 'books_original:${book.id}'),
        isNull,
      );
    },
  );
}

void _encodingRoundtrips() {
  for (final encoding in ['utf8-bom', 'utf16-le', 'utf16-be', 'gbk']) {
    test('TXT keeps $encoding source bytes after source deletion', () async {
      final fixture = await _Fixture.create();
      final bytes = switch (encoding) {
        'utf8-bom' => [0xef, 0xbb, 0xbf, ...utf8.encode('普通正文\r\n')],
        'utf16-le' => [
          0xff,
          0xfe,
          for (final unit in '普通正文\r\n'.codeUnits) ...[unit & 255, unit >> 8],
        ],
        'utf16-be' => [
          0xfe,
          0xff,
          for (final unit in '普通正文\r\n'.codeUnits) ...[unit >> 8, unit & 255],
        ],
        // GBK: 普通正文 followed by CRLF.
        _ => [0xc6, 0xd5, 0xcd, 0xa8, 0xd5, 0xfd, 0xce, 0xc4, 13, 10],
      };
      final input = await File(
        '${fixture.root.path}/原名.TXT',
      ).writeAsBytes(bytes);
      final book = await fixture.library.importLocal(input);
      await input.delete();
      final destination = File('${fixture.root.path}/recovered.txt');
      final output = ProtectedBookExport(
        android: false,
        chooseLocation: (name) async {
          expect(name, '原名.TXT');
          return destination.path;
        },
        temporaryDirectory: () async => fixture.root,
      );
      await fixture.library.exportOriginal(
        book,
        CancellationToken(),
        output: output,
      );
      expect(await destination.readAsBytes(), bytes);
      final original = (await fixture.library.originalStatus(book)).original!;
      expect(original.extension, '.TXT');
      expect(original.format, 'txt');
      expect(original.digest, sha256.convert(bytes).toString());
      final backup = await BackupService(fixture.db).export();
      expect(backup, isNot(contains('books_original:')));
    });
  }
}

void _legacyOriginalTest() {
  test(
    'legacy TXT reports missing and only accepts matching raw bytes',
    () async {
      final fixture = await _Fixture.create();
      final source = await File(
        '${fixture.root.path}/source.txt',
      ).writeAsString('普通正文');
      final book = await fixture.library.importLocal(source);
      final entry = (await fixture.store.entry(book))!;
      await fixture.store.saveBook(
        book,
        favorite: false,
        last: entry.chapters.single,
        position: .42,
      );
      final shelfBefore = await fixture.store.read('books_shelf:${book.id}');
      await fixture.db.write('DELETE FROM app_meta WHERE key=?', [
        'books_original:${book.id}',
      ]);
      expect(
        (await fixture.library.originalStatus(book)).state,
        BookOriginalState.missing,
      );
      final wrong = await File(
        '${fixture.root.path}/wrong.txt',
      ).writeAsString('其他正文');
      await expectLater(
        fixture.library.replenishOriginal(book, wrong),
        throwsFormatException,
      );
      expect(
        (await fixture.library.originalStatus(book)).state,
        BookOriginalState.missing,
      );
      await fixture.library.replenishOriginal(book, source);
      expect(
        (await fixture.library.originalStatus(book)).state,
        BookOriginalState.available,
      );
      expect(await fixture.store.read('books_shelf:${book.id}'), shelfBefore);
    },
  );
}

void _privateOriginalTest() {
  test(
    'private TXT original moves with vault and cannot copy while locked',
    () async {
      final fixture = await _Fixture.create();
      final input = await File(
        '${fixture.root.path}/private.txt',
      ).writeAsString('合成私密测试正文');
      final book = await fixture.library.importLocal(input);
      final key = 'books_original:${book.id}';
      await fixture.store.vault.create('secret-123');
      await fixture.store.moveToVault(book);
      expect(await fixture.store.read(key), isNull);
      expect(await fixture.store.readBookValue(book, key), isA<Map>());
      fixture.store.vault.lock();
      expect(
        (await fixture.library.originalStatus(book)).state,
        BookOriginalState.locked,
      );
      await expectLater(
        fixture.library.exportOriginal(book, CancellationToken()),
        throwsA(isA<Exception>()),
      );
      await fixture.store.vault.unlock('secret-123');
      expect(
        (await fixture.library.originalStatus(book)).state,
        BookOriginalState.available,
      );
      await fixture.store.moveOutOfVault(book);
      await fixture.library.removeLocalBook(book);
      expect(await fixture.store.read(key), isNull);
    },
  );
}

void _originalExportTests() {
  test(
    'policy revocation during original picker preserves existing target',
    () async {
      final fixture = await _Fixture.create();
      final input = await File(
        '${fixture.root.path}/source.txt',
      ).writeAsString('普通正文');
      final book = await fixture.library.importLocal(input);
      final destination = await File(
        '${fixture.root.path}/existing.txt',
      ).writeAsString('保留文件');
      final output = ProtectedBookExport(
        android: false,
        chooseLocation: (_) async {
          fixture.policy.refresh();
          return destination.path;
        },
        temporaryDirectory: () async => fixture.root,
      );
      await expectLater(
        fixture.library.exportOriginal(
          book,
          CancellationToken(),
          output: output,
        ),
        throwsA(isA<ContentBlocked>()),
      );
      expect(await destination.readAsString(), '保留文件');
    },
  );
}

void _originalLockExportTest() {
  test('locking a private book interrupts its active Android writer', () async {
    final fixture = await _Fixture.create();
    final source = await File(
      '${fixture.root.path}/private.txt',
    ).writeAsString('用于锁库测试的合成原件。');
    final book = await fixture.library.importLocal(source);
    final vault = fixture.store.vault;
    await vault.create('fixture-password');
    await fixture.store.moveToVault(book);
    const channel = MethodChannel('test/local_original_lock');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final writing = Completer<void>();
    final cancelled = Completer<void>();
    final release = Completer<void>();
    final commits = <bool>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'chooseProtectedBookExport':
          return true;
        case 'writeProtectedBookExport':
          writing.complete();
          await release.future;
        case 'cancelProtectedBookExport':
          cancelled.complete();
        case 'finishProtectedBookExport':
          commits.add((call.arguments as Map)['commit'] == true);
          return false;
      }
      return null;
    });
    final saving = expectLater(
      fixture.library.exportOriginal(
        book,
        CancellationToken(),
        output: ProtectedBookExport(
          android: true,
          channel: channel,
          temporaryDirectory: () async => fixture.root,
        ),
      ),
      throwsA(isA<BookExportInterrupted>()),
    );
    await writing.future.timeout(const Duration(seconds: 5));
    try {
      vault.lock();
      await cancelled.future.timeout(const Duration(seconds: 2));
    } finally {
      release.complete();
      await saving;
    }
    expect(commits, [false]);
    expect(
      fixture.root.listSync().whereType<Directory>().any(
        (dir) => dir.path.contains('zero-book-export-'),
      ),
      isFalse,
    );
  });
}

void _originalIntegrityTests() {
  test(
    'corrupted raw original is rejected before opening the picker',
    () async {
      final fixture = await _Fixture.create();
      final input = await File(
        '${fixture.root.path}/source.txt',
      ).writeAsString('普通正文');
      final book = await fixture.library.importLocal(input);
      final key = 'books_original:${book.id}';
      final raw = Map<String, Object?>.from(
        (await fixture.store.read(key)) as Map,
      );
      raw['content'] = base64Encode(utf8.encode('篡改正文'));
      await fixture.store.write(key, raw);
      expect(
        (await fixture.library.originalStatus(book)).state,
        BookOriginalState.corrupt,
      );
      final output = ProtectedBookExport(
        android: false,
        chooseLocation: (_) async => fail('must reject before picker'),
        temporaryDirectory: () async => fixture.root,
      );
      await expectLater(
        fixture.library.exportOriginal(
          book,
          CancellationToken(),
          output: output,
        ),
        throwsFormatException,
      );
    },
  );

  test('a PDF renamed to TXT is rejected as a format mismatch', () async {
    final fixture = await _Fixture.create();
    final source = await File(
      '${fixture.root.path}/fake.txt',
    ).writeAsBytes(samplePdf());
    await expectLater(
      fixture.library.importLocal(source),
      throwsFormatException,
    );
    expect(await fixture.store.shelf(), isEmpty);
  });
}

void _authorizationTest() {
  test(
    'authorization revoked while awaiting the transaction leaves no data',
    () async {
      final fixture = await _Fixture.create();
      final entered = Completer<void>();
      final release = Completer<void>();
      final hold = fixture.db.atomic(() async {
        entered.complete();
        await release.future;
      });
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await hold;
      });
      await entered.future;
      final checked = Completer<void>();
      var allowed = true;
      fixture.library = LocalBookLibrary(
        store: fixture.store,
        documents: fixture.library.documents,
        policy: fixture.policy,
        bookAllowed: (_) {
          if (!checked.isCompleted) checked.complete();
          return allowed;
        },
      );
      final file = await File(
        '${fixture.root.path}/sample.txt',
      ).writeAsString('普通正文');
      final importing = expectLater(
        fixture.library.importLocal(file),
        throwsA(isA<ContentBlocked>()),
      );
      await checked.future;
      allowed = false;
      release.complete();
      await hold;
      await importing;
      expect(await fixture.store.shelf(), isEmpty);
      expect(
        await fixture.db.rows(
          "SELECT * FROM app_meta WHERE key GLOB 'books_text:*'",
        ),
        isEmpty,
      );
    },
  );
}

final class _Fixture {
  _Fixture(this.root, this.db, this.settings, this.supervision, this.policy)
    : store = BookStore(db) {
    library = LocalBookLibrary(
      store: store,
      documents: Directory('${root.path}/documents'),
      policy: policy,
      bookAllowed: (_) => true,
    );
  }

  final Directory root;
  final AppDatabase db;
  final SettingsController settings;
  final SupervisionController supervision;
  final ContentPolicy policy;
  final BookStore store;
  late LocalBookLibrary library;

  static Future<_Fixture> create() async {
    final root = await Directory.systemTemp.createTemp('local-book-library-');
    final db = AppDatabase.memory();
    final settings = SettingsController(db);
    final supervision = SupervisionController(db);
    final policy = ContentPolicy(settings, supervision);
    final fixture = _Fixture(root, db, settings, supervision, policy);
    addTearDown(() async {
      fixture.store.vault.dispose();
      policy.dispose();
      supervision.dispose();
      settings.dispose();
      await db.close();
      await root.delete(recursive: true);
    });
    await settings.load();
    await supervision.load();
    return fixture;
  }
}

import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/data/local_book_library.dart';
import 'package:zero_player/features/books/domain/book_original.dart';
import 'package:zero_player/features/settings/application/settings_controller.dart';
import 'package:zero_player/features/supervision/application/content_policy.dart';
import 'package:zero_player/features/supervision/application/supervision_controller.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('TXT original survives source deletion and SQLite cold reopen', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp('p0-original-native-');
      _LibrarySession? session;
      try {
        // Exact BOM, UTF-16 LE and CRLF must survive parsing and persistence.
        const text = '第一章\r\n合成正文😀\r\n';
        final bytes = <int>[
          0xff,
          0xfe,
          for (final unit in text.codeUnits) ...[unit & 255, unit >> 8],
        ];
        final input = await File('${root.path}/原始名称.TXT').writeAsBytes(bytes);
        session = await _LibrarySession.open(root);
        final book = await session.library.importLocal(input);
        final original = (await session.library.originalStatus(book)).original!;
        expect(original.filename, '原始名称.TXT');
        expect(original.extension, '.TXT');
        expect(original.format, 'txt');
        expect(original.digest, sha256.convert(bytes).toString());
        await input.delete();
        await session.close();
        session = await _LibrarySession.open(root);
        expect(
          (await session.library.originalStatus(book)).state,
          BookOriginalState.available,
        );
        final existing = File('${root.path}/existing.TXT');
        await existing.writeAsString('已有目标内容');
        await expectLater(
          session.library.exportOriginal(
            book,
            CancellationToken(),
            output: ProtectedBookExport(
              chooseLocation: (_) async => existing.path,
              temporaryDirectory: () async => root,
            ),
          ),
          throwsFormatException,
        );
        expect(await existing.readAsString(), '已有目标内容');
        final destination = File('${root.path}/restored.TXT');
        await session.library.exportOriginal(
          book,
          CancellationToken(),
          output: ProtectedBookExport(
            chooseLocation: (name) async {
              expect(name, original.filename);
              return destination.path;
            },
            temporaryDirectory: () async => root,
          ),
        );
        expect(await destination.readAsBytes(), bytes);
        expect(
          sha256.convert(await destination.readAsBytes()).toString(),
          original.digest,
        );
        final entry = (await session.store.entry(book))!;
        expect(
          await session.store.text(book, entry.chapters.single),
          contains('合成正文😀'),
        );
      } finally {
        await session?.close();
        await root.delete(recursive: true);
      }
    });
  });
}

final class _LibrarySession {
  _LibrarySession(this.root)
    : db = AppDatabase(File('${root.path}/library.sqlite'));
  final Directory root;
  final AppDatabase db;
  late final settings = SettingsController(db);
  late final supervision = SupervisionController(db);
  late final policy = ContentPolicy(settings, supervision);
  late final store = BookStore(db);
  late final library = LocalBookLibrary(
    store: store,
    documents: Directory('${root.path}/documents'),
    policy: policy,
    bookAllowed: (_) => true,
  );
  bool _closed = false;

  static Future<_LibrarySession> open(Directory root) async {
    final session = _LibrarySession(root);
    await session.settings.load();
    await session.supervision.load();
    return session;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    policy.dispose();
    supervision.dispose();
    settings.dispose();
    await db.close();
  }
}

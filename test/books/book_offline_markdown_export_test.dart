import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/data/book_chapter_policy.dart';
import 'package:zero_player/features/books/data/book_offline_export.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_export_format_dialog.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/book_fixture_source.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('protected offline chapter export', () {
    final fixture = _ExportFixture();
    setUp(fixture.prepare);
    test(
      'offers Markdown with ordered literal chapters and preserves TXT',
      fixture.checkFormats,
    );
    test(
      'an updated replacement rule rejects the staged Markdown file',
      fixture.checkRevocation,
    );
    test(
      'exports all chapters with the chosen revision and refuses gaps or stale sources',
      fixture.checkEditedVersion,
    );
  });

  testWidgets('the text selector supports Markdown and cancel', _checkSelector);
}

final class _ExportFixture {
  static const channel = MethodChannel('test/offline-markdown-export');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late AppServices services;
  late Book book;
  late BookChapter first, second, missing;
  late BookOfflineExport exporter;
  static const text =
      '第一段 *原文*\n![外部图片](https://media.example/a.png)\n'
      '<img src="https://media.example/a.png">\n4. 原文中的编号';

  Future<void> prepare() async {
    root = await Directory.systemTemp.createTemp('offline-markdown-test-');
    services = AppServices.scoped(root, AppDatabase.memory());
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await services.close();
      await root.delete(recursive: true);
    });
    await services.settings.load();
    await services.supervision.load();
    final books = services.books;
    final source = bookFixtureSource('markdown.example');
    await books.importSources([source]);
    await books.saveSource(source, {'enabled': true});
    book = Book(
      source.id,
      BookKind.text,
      '书名 # 一',
      '甲 & 乙',
      source.endpoint.resolve('/book'),
    );
    first = BookChapter('第一章 [开头]', source.endpoint.resolve('/chapter/1'));
    second = BookChapter('第二章', source.endpoint.resolve('/chapter/2'));
    missing = BookChapter('未下载章节', source.endpoint.resolve('/chapter/3'));
    await books.store.saveText(book, first, text);
    await books.store.saveText(book, second, '第二章正文');
    exporter = BookOfflineExport(
      books,
      output: ProtectedBookExport(
        android: true,
        channel: channel,
        temporaryDirectory: () async => root,
      ),
    );
  }

  Future<void> checkFormats() async {
    final selections = <(String, String)>[];
    final bodies = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      switch (call.method) {
        case 'chooseProtectedBookExport':
          selections.add((args['name'] as String, args['mime'] as String));
          return true;
        case 'writeProtectedBookExport':
          bodies.add(await File(args['path'] as String).readAsString());
        case 'finishProtectedBookExport':
          expect(args['commit'], isTrue);
          return true;
      }
      return null;
    });
    final catalog = [second, missing, first];
    expect(
      await exporter.save(
        book,
        catalog,
        CancellationToken(),
        visible: () => true,
      ),
      2,
    );
    expect(
      await exporter.save(
        book,
        catalog,
        CancellationToken(),
        visible: () => true,
        textFormat: BookTextExportFormat.markdown,
      ),
      2,
    );

    expect(selections, [
      ('书名 # 一.txt', 'text/plain'),
      ('书名 # 一.md', 'text/markdown'),
    ]);
    expect(
      bodies.first,
      '书名 # 一\n甲 & 乙\n\n第二章\n\n第二章正文\n\n第一章 [开头]\n\n$text\n\n',
    );
    expect(
      bodies.last,
      [
        r'# 书名 \# 一',
        '',
        r'甲 \& 乙',
        '',
        '## 第二章',
        '',
        '第二章正文',
        '',
        r'## 第一章 \[开头\]',
        '',
        r'第一段 \*原文\*',
        r'\!\[外部图片\]\(https://media.example/a.png\)',
        r'\<img src\="https://media.example/a.png"\>',
        r'4\. 原文中的编号',
        '',
        '',
      ].join('\n'),
    );
  }

  Future<void> checkRevocation() async {
    const password = 'fixture-password';
    final supervision = services.supervision;
    await supervision.saveCredentials(
      await supervision.prepareCredentials(password),
    );
    await supervision.execute(
      SensitiveOperation.supervision,
      () => supervision.setEnabled(false),
      password: password,
    );
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'chooseProtectedBookExport') {
        await supervision.execute(
          SensitiveOperation.supervision,
          () => services.books.chapterPolicy.saveRules([
            const BookTextReplacement('第一段', '第一章'),
          ]),
          password: password,
        );
        return true;
      }
      if (call.method == 'finishProtectedBookExport') {
        expect((call.arguments as Map)['commit'], isFalse);
        return false;
      }
      return null;
    });
    await expectLater(
      exporter.save(
        book,
        [first],
        CancellationToken(),
        visible: () => true,
        textFormat: BookTextExportFormat.markdown,
      ),
      throwsA(isA<ContentBlocked>()),
    );
    expect(calls, ['chooseProtectedBookExport', 'finishProtectedBookExport']);
    expect(
      await root
          .list()
          .where((entity) => entity.path.contains('zero-book-export-'))
          .toList(),
      isEmpty,
    );
  }

  Future<void> checkEditedVersion() async {
    final books = services.books;
    final token = CancellationToken();
    final proof = await books.downloadGuard.capture(book, second, book, second);
    Future<void> download(String body) => books.store.saveProvenText(
      book,
      second,
      body,
      proof,
      () => books.downloadGuard.validate(proof),
    );
    const original = '第二章正文😊';
    await download(original);
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).read(book, second, token);
    final variants = BookChapterVariants(books, book, second);
    final branch = await variants.adopt(
      anchor: snapshot.anchor(5, 7),
      start: 5,
      end: 7,
      name: '采用分支',
      text: ' *改写*',
      token: token,
    );
    final version = await variants.read(
      branchId: branch.id,
      revision: branch.revisions.single,
      token: token,
    );
    final bodies = <String>[];
    var selections = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final arguments = call.arguments as Map;
      switch (call.method) {
        case 'chooseProtectedBookExport':
          selections++;
          expect(arguments['name'], startsWith('书名 # 一 - 采用分支.'));
          return true;
        case 'writeProtectedBookExport':
          bodies.add(await File(arguments['path'] as String).readAsString());
        case 'finishProtectedBookExport':
          expect(arguments['commit'], isTrue);
          return true;
      }
      return null;
    });
    Future<int> save(List<BookChapter> catalog, BookTextExportFormat format) =>
        exporter.save(
          book,
          catalog,
          token,
          visible: () => true,
          textFormat: format,
          version: (
            label: branch.name,
            chapters: [
              (
                chapterId: second.id,
                sourceDigest: version.sourceDigest,
                proofFingerprint: null,
                original: version.original,
                modified: version.modified,
              ),
            ],
          ),
        );
    const txt = BookTextExportFormat.plainText;
    const md = BookTextExportFormat.markdown;
    await expectLater(
      save([first, second, missing], txt),
      throwsFormatException,
    );
    expect(selections, 0);
    expect(await save([first, second], txt), 2);
    expect(await save([first, second], md), 2);
    expect(
      bodies.first,
      '书名 # 一\n甲 & 乙\n\n第一章 [开头]\n\n$text\n\n第二章\n\n第二章正文 *改写*\n\n',
    );
    expect(bodies.last, contains('## 第二章\n\n第二章正文 \\*改写\\*\n\n'));
    expect((await books.store.provenText(book, second))!.body, original);
    await download('来源出了新版');
    await expectLater(save([first, second], txt), throwsFormatException);
    expect(selections, 2);
  }
}

Future<void> _checkSelector(WidgetTester tester) async {
  BookTextExportFormat? result;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => FilledButton(
            onPressed: () async => result = await chooseOfflineBookExportFormat(
              context,
              BookKind.text,
            ),
            child: const Text('导出'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('导出'));
  await tester.pumpAndSettle();
  expect(find.text('普通文本 (.txt)'), findsOneWidget);
  await tester.tap(find.text('Markdown (.md)'));
  await tester.pumpAndSettle();
  expect(result, BookTextExportFormat.markdown);
  await tester.tap(find.text('导出'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  expect(result, isNull);
}

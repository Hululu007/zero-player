import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_detail_page.dart';
import 'package:zero_player/features/books/presentation/books_page.dart';

import '../../test_support/mobile_app_fixture.dart';

void main() {
  testWidgets(
    'book detail replenishes a legacy original and saves identical bytes',
    _checkOriginal,
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  testWidgets(
    'local work backup and restore are reachable from book detail and the novel module',
    _checkWorkPackage,
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}

Future<void> _checkWorkPackage(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final source = File('${fixture.directory.path}/离线作品.txt');
  final archive = File('${fixture.directory.path}/恢复.zpwork');
  final books = fixture.services.books;
  const body = '第一章\n离线恢复的原文。';
  final book = (await tester.runAsync(() async {
    await source.writeAsString(body);
    return books.importLocal(source);
  }))!;
  final previousPicker = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _OriginalPicker(archive.path, archive.path);
  addTearDown(() => FileSelectorPlatform.instance = previousPicker);
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    paths,
    (_) async => fixture.directory.path,
  );
  addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
  await tester.pumpWidget(
    MaterialApp(
      home: BookDetailPage(services: fixture.services, initial: book),
    ),
  );
  final original = find.widgetWithText(OutlinedButton, '原文件');
  await fixture.waitFor(
    tester,
    () =>
        original.evaluate().isNotEmpty &&
        tester.widget<OutlinedButton>(original).onPressed != null,
  );
  await tester.ensureVisible(original);
  await tester.tap(original);
  await fixture.waitFor(tester, () => find.text('备份作品').evaluate().isNotEmpty);
  await tester.tap(find.text('备份作品'));
  await fixture.waitFor(
    tester,
    () => find.text('已保存作品包').evaluate().isNotEmpty,
  );

  await tester.runAsync(() async {
    await source.delete();
    await books.localBooks.removeLocalBook(book);
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: BooksPage(
          services: fixture.services,
          kind: BookKind.text,
          initialTab: 1,
        ),
      ),
    ),
  );
  final picker = find.byTooltip('导入图书或作品包');
  await fixture.waitFor(
    tester,
    () => picker.hitTestable().evaluate().isNotEmpty,
  );
  await tester.tap(picker);
  await fixture.waitFor(
    tester,
    () => find.widgetWithText(FilledButton, '恢复作品').evaluate().isNotEmpty,
  );
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  expect(await tester.runAsync(() => books.store.entry(book)), isNull);
  await tester.tap(picker);
  await fixture.waitFor(
    tester,
    () => find.widgetWithText(FilledButton, '恢复作品').evaluate().isNotEmpty,
  );
  await tester.tap(find.widgetWithText(FilledButton, '恢复作品'));
  await fixture.waitFor(
    tester,
    () => find.byType(BookDetailPage).evaluate().isNotEmpty,
  );
  final restored = (await tester.runAsync(() => books.store.entry(book)))!;
  expect(restored.book.id, book.id);
  expect(
    await tester.runAsync(
      () => books.store.text(restored.book, restored.chapters.single),
    ),
    contains('离线恢复的原文。'),
  );
  expect(tester.takeException(), isNull);
}

Future<void> _checkOriginal(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final source = File('${fixture.directory.path}/导入原件.TXT');
  final target = File('${fixture.directory.path}/另存原件.TXT');
  final bytes = [0xef, 0xbb, 0xbf, ...utf8.encode('第一章\r\n合成正文。😊\r\n')];
  final books = fixture.services.books;
  late Book book;
  await tester.runAsync(() async {
    await source.writeAsBytes(bytes);
    book = await books.importLocal(source);
    await books.store.write('books_original:${book.id}', null);
  });
  final previousPicker = FileSelectorPlatform.instance;
  final picker = _OriginalPicker(source.path, target.path);
  FileSelectorPlatform.instance = picker;
  addTearDown(() => FileSelectorPlatform.instance = previousPicker);
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    paths,
    (_) async => fixture.directory.path,
  );
  addTearDown(() => messenger.setMockMethodCallHandler(paths, null));

  await tester.pumpWidget(
    MaterialApp(
      home: BookDetailPage(services: fixture.services, initial: book),
    ),
  );
  final original = find.widgetWithText(OutlinedButton, '原文件');
  await fixture.waitFor(
    tester,
    () =>
        original.evaluate().isNotEmpty &&
        tester.widget<OutlinedButton>(original).onPressed != null,
  );
  await tester.ensureVisible(original);
  await tester.tap(original);
  await fixture.waitFor(tester, () => find.text('选择原文件').evaluate().isNotEmpty);
  expect(find.textContaining('原文件待补齐'), findsOneWidget);
  await tester.tap(find.text('选择原文件'));
  await fixture.waitFor(
    tester,
    () => find.text('已校验并补齐原文件').evaluate().isNotEmpty,
  );
  await tester.runAsync(source.delete);
  tester
      .state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger))
      .removeCurrentSnackBar();
  await tester.pumpAndSettle();

  await tester.tap(original);
  await fixture.waitFor(tester, () => find.text('另存原文件').evaluate().isNotEmpty);
  expect(find.text('导入原件.TXT'), findsOneWidget);
  await tester.tap(find.text('另存原文件'));
  await fixture.waitFor(
    tester,
    () => find.text('已另存原文件').evaluate().isNotEmpty,
  );
  expect(picker.suggestedName, '导入原件.TXT');
  final restored = (await tester.runAsync(target.readAsBytes))!;
  expect(restored, bytes);
  expect(sha256.convert(restored).toString(), book.uri.path);
  expect(tester.takeException(), isNull);
}

final class _OriginalPicker extends FileSelectorPlatform {
  _OriginalPicker(this.source, this.target);
  final String source;
  final String target;
  String? suggestedName;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile(source);

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    suggestedName = options.suggestedName;
    return FileSaveLocation(target);
  }
}

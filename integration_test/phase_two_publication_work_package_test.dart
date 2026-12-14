import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/publications/presentation/publications_page.dart';

import '../test_support/local_book_fixtures.dart';

const _saveChannel = MethodChannel('zero_player/platform');
const _openChannel = MethodChannel('zero_player/publications_files');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'the Android publication shelf restores its exact PDF with the source absent',
    _restoreOnAndroid,
    skip: !Platform.isAndroid,
  );
  testWidgets(
    'Android publication import retains and exports a local ZIP independently of its member',
    _keepZipOnAndroid,
    skip: !Platform.isAndroid,
  );
}

Future<void> _keepZipOnAndroid(WidgetTester tester) async {
  final root = await (await getTemporaryDirectory()).createTemp('zip-work-');
  final services = await _newLibrary(root, 'library');
  final module = services.publications;
  final member = sampleKindle();
  const path = 'books/Local.AZW';
  final archive = Uint8List.fromList(
    ZipEncoder().encode(
      Archive()..addFile(ArchiveFile(path, member.length, member)),
    ),
  );
  final document = _DocumentFixture('Local.ZIP', archive);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_openChannel, document.choose);
  try {
    await tester.pumpWidget(_shelf(services));
    final import = find.text('本地导入').hitTestable();
    await _until(tester, () => import.evaluate().isNotEmpty);
    await tester.tap(import);
    final keep = find
        .widgetWithText(CheckboxListTile, '保留 ZIP 原包')
        .hitTestable();
    await _until(tester, () => keep.evaluate().isNotEmpty);
    await tester.tap(keep);
    await tester.pump();
    expect(tester.widget<CheckboxListTile>(keep).value, isTrue);
    final selection = find.textContaining(path).hitTestable();
    await _until(tester, () => selection.evaluate().isNotEmpty);
    await tester.tap(selection);
    await _until(tester, () => find.text('图书已入库').evaluate().isNotEmpty);
    expect(document.releases, 1);

    final holding = (await module.library.holdings()).single;
    expect(holding.hasWorkArchive, isTrue);
    final owner = module.library.workArchives.owner(holding.id);
    final target = File('${root.path}/export.ZIP');
    messenger.setMockMethodCallHandler(_saveChannel, (call) async {
      final args = call.arguments as Map;
      switch (call.method) {
        case 'chooseProtectedBookExport':
          expect(args['name'], 'Local.ZIP');
          expect(args['mime'], 'application/zip');
          expect(args['publicationId'], owner);
          return true;
        case 'writeProtectedBookExport':
          expect(args['expectedBytes'], archive.length);
          expect(args['expectedDigest'], sha256.convert(archive).toString());
          await File(args['path'] as String).copy(target.path);
          return null;
        case 'finishProtectedBookExport':
          expect(args['commit'], isTrue);
          return true;
        default:
          throw MissingPluginException(call.method);
      }
    });
    ScaffoldMessenger.of(
      tester.element(find.byType(Scaffold)),
    ).hideCurrentSnackBar();
    final actions = find.byTooltip('图书操作').hitTestable();
    await _until(tester, () => actions.evaluate().isNotEmpty);
    await tester.tap(actions);
    await tester.pumpAndSettle();
    await tester.tap(find.text('另存 ZIP 原包'));
    await _until(tester, () => find.text('已另存 ZIP 原包').evaluate().isNotEmpty);
    expect(await target.readAsBytes(), archive);
    expect(
      await module.space
          .managedFile(holding.digest, holding.format)
          .readAsBytes(),
      member,
    );
    expect((await module.space.usage()).used, archive.length + member.length);
  } finally {
    messenger.setMockMethodCallHandler(_saveChannel, null);
    messenger.setMockMethodCallHandler(_openChannel, null);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _restoreOnAndroid(WidgetTester tester) async {
  final root = await (await getTemporaryDirectory()).createTemp('pdf-work-');
  final source = await _newLibrary(root, 'source');
  final restored = await _newLibrary(root, 'restored');
  final fixture = samplePdf(secondPageText: 'A second page stays offline');
  final hash = sha256.convert(fixture).toString();
  final original = await File('${root.path}/Manual.PDF').writeAsBytes(fixture);
  final work = File('${root.path}/Manual.zpwork');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  try {
    expect(await source.publications.workflow.importLocal(original), hash);
    messenger.setMockMethodCallHandler(_saveChannel, (call) async {
      final args = call.arguments as Map;
      switch (call.method) {
        case 'chooseProtectedBookExport':
          expect(args['name'], 'Manual.zpwork');
          expect(args['mime'], 'application/octet-stream');
          return true;
        case 'writeProtectedBookExport':
          await File(args['path'] as String).copy(work.path);
          return null;
        case 'finishProtectedBookExport':
          return true;
        default:
          throw MissingPluginException(call.method);
      }
    });
    await tester.pumpWidget(_shelf(source));
    final actions = find.byTooltip('图书操作').hitTestable();
    await _until(tester, () => actions.evaluate().isNotEmpty);
    await tester.tap(actions);
    await tester.pumpAndSettle();
    await tester.tap(find.text('备份作品包'));
    await _until(tester, () => find.text('已保存作品包').evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await original.delete();
    final sourceHolding = (await source.publications.library.holdings()).single;
    await source.publications.space
        .managedFile(sourceHolding.digest, sourceHolding.format)
        .delete();
    await source.close();

    final document = _DocumentFixture(
      'Manual.zpwork',
      await work.readAsBytes(),
    );
    messenger.setMockMethodCallHandler(_openChannel, document.choose);
    await _restoreFromShelf(tester, restored);
    expect(document.releases, 2);
    await _checkPdf(restored, hash);
    final holdings = await restored.publications.library.holdings();
    final managed = restored.publications.space.managedFile(
      hash,
      holdings.single.format,
    );
    expect(await managed.length(), fixture.length);
    for (final missing in [false, true]) {
      if (missing) {
        // Simulate external file loss in the isolated destination library.
        await managed.delete();
        expect(await managed.exists(), isFalse);
      }
      await _reimportExisting(tester, restored);
      await _checkPdf(restored, hash);
      final usage = await restored.publications.space.usage();
      expect(usage.used, fixture.length);
      expect(usage.reserved, 0);
    }
    expect(document.releases, 4);
    debugPrint(
      'ZP_PDF_WORK_RESTORED cancelled=1 duplicate=1 repaired=1 pages=2',
    );
  } finally {
    messenger.setMockMethodCallHandler(_saveChannel, null);
    messenger.setMockMethodCallHandler(_openChannel, null);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await restored.close();
    await source.close();
    await root.delete(recursive: true);
  }
}

final class _DocumentFixture {
  _DocumentFixture(this.name, this.bytes);

  final String name;
  final Uint8List bytes;
  var _offset = 0;
  var releases = 0;

  Future<Object?> choose(MethodCall call) async {
    switch (call.method) {
      case 'choose':
        _offset = 0;
        return {'name': name, 'size': bytes.length};
      case 'read':
        final end = (_offset + 512 * 1024).clamp(0, bytes.length);
        final result = Uint8List.sublistView(bytes, _offset, end);
        _offset = end;
        return result;
      case 'release':
        releases++;
        return null;
      default:
        throw MissingPluginException(call.method);
    }
  }
}

Future<void> _restoreFromShelf(
  WidgetTester tester,
  AppServices services,
) async {
  await tester.pumpWidget(_shelf(services));
  final open = find.text('本地导入').hitTestable();
  await _until(tester, () => open.evaluate().isNotEmpty);
  final confirm = find.widgetWithText(FilledButton, '恢复作品');
  await tester.tap(open);
  await _until(tester, () => confirm.evaluate().isNotEmpty);
  expect(find.text('Manual.PDF'), findsOneWidget);
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  expect(await services.publications.library.holdings(), isEmpty);
  await tester.tap(open);
  await _until(tester, () => confirm.evaluate().isNotEmpty);
  await tester.tap(confirm);
  await _until(tester, () => find.text('图书已入库').evaluate().isNotEmpty);
}

Future<void> _reimportExisting(
  WidgetTester tester,
  AppServices services,
) async {
  ScaffoldMessenger.of(
    tester.element(find.byType(Scaffold)),
  ).hideCurrentSnackBar();
  await tester.pumpAndSettle();
  final open = find.text('本地导入').hitTestable();
  await _until(tester, () => open.evaluate().length == 1);
  await tester.tap(open);
  final confirm = find.widgetWithText(FilledButton, '恢复作品');
  await _until(tester, () => confirm.evaluate().isNotEmpty);
  expect(find.text('书库已有此书目，可补齐原件和缺少的记录。'), findsOneWidget);
  await tester.tap(confirm);
  await _until(tester, () => find.text('图书已入库').evaluate().isNotEmpty);
  expect(await services.publications.library.holdings(), hasLength(1));
}

Future<void> _checkPdf(AppServices services, String hash) async {
  final module = services.publications;
  final holding = (await module.library.holdings()).single;
  final opened = await module.library.open(holding, CancellationToken());
  try {
    expect(
      await module.library.originalFilename(holding, opened),
      'Manual.PDF',
    );
    expect((await sha256.bind(opened.file.openRead()).single).toString(), hash);
    expect(holding.digest, hash);
    final pdf = await PdfDocument.openFile(opened.file.path);
    try {
      expect(pdf.pages, hasLength(2));
      expect((await pdf.loadOutline()).single.title, 'Second chapter');
      expect(
        (await pdf.pages.last.loadStructuredText()).fullText,
        contains('A second page stays offline'),
      );
    } finally {
      await pdf.dispose();
    }
  } finally {
    await module.space.unlease(opened.lease);
  }
}

Widget _shelf(AppServices services) => MaterialApp(
  home: Scaffold(
    body: PublicationsPage(
      module: services.publications,
      books: services.books,
      platform: services.platform,
      entry: PublicationPageEntry.library,
    ),
  ),
);

Future<AppServices> _newLibrary(Directory root, String name) async {
  final directory = await Directory('${root.path}/$name').create();
  final services = AppServices.scoped(
    directory,
    AppDatabase(File('${directory.path}/library.sqlite')),
  );
  await services.settings.load();
  await services.supervision.load();
  return services;
}

Future<void> _until(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 180 && !ready(); attempt++) {
    await tester.pump(const Duration(milliseconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(ready(), isTrue);
}

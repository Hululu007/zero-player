import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/data/book_creative_drafts.dart';
import 'package:zero_player/features/books/domain/book_original.dart';
import 'package:zero_player/features/books/domain/rich_document_access.dart';
import 'package:zero_player/features/publications/application/publication_output.dart';
import 'package:zero_player/features/publications/application/publication_workflow.dart';
import 'package:zero_player/features/publications/data/publication_documents.dart';
import 'package:zero_player/features/publications/data/publication_reading.dart';
import 'package:zero_player/features/publications/data/publication_store.dart';
import 'package:zero_player/features/publications/data/publication_work_file.dart';
import 'package:zero_player/features/publications/domain/publication.dart';
import 'package:zero_player/features/publications/domain/publication_library.dart';
import 'package:zero_player/features/publications/presentation/publications_page.dart';

import '../../test_support/local_book_fixtures.dart';
import '../../test_support/mobile_app_fixture.dart';

const RichDocumentPosition _position = (
  index: 0,
  horizontal: true,
  verticalPage: 0,
  sourceOffset: null,
  offset: 0.0,
  fraction: .42,
  pdfAnchor: null,
);
final _drafts = {
  'a' * 64: {
    'original': '原文片段',
    'draft': '离线创意草稿',
    'history': ['初次试写', '采用前版本'],
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final (name, format, bytes) in [
    ('源作品.MOBI', PublicationFormat.mobi, sampleKindle()),
    ('源作品.AZW', PublicationFormat.mobi, sampleKindle()),
    ('源作品.AZW3', PublicationFormat.azw3, sampleKindle(kf8: true)),
    ('源作品.EPUB', PublicationFormat.epub, _publicationEpub()),
  ]) {
    test(
      'an offline work package restores the original $name',
      () => _roundTrip(name, format, bytes),
    );
  }
  test(
    'an out-of-range reading position rolls back the restored original and drafts',
    _rejectPosition,
  );
  test(
    'an under-quota restore leaves the existing library resident',
    _lowSpace,
  );
  test('startup recovers an original moved before commit', _recoverInterrupted);
  testWidgets(
    'the publication shelf backs up and previews a work before confirmation',
    _shelfActions,
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}

Future<void> _roundTrip(
  String name,
  PublicationFormat format,
  List<int> bytes,
) async {
  final root = await _testRoot();
  final original = await File('${root.path}/$name').writeAsBytes(bytes);
  final source = await _services(root, 'source');
  final holding = await _seed(source, original);
  final digest = sha256.convert(bytes).toString();
  expect(holding.digest, digest);
  expect(holding.format, format);
  final target = File('${root.path}/离线作品.zpwork');
  await _exportFixture(source, holding, target);
  await original.delete();
  await source.close();

  final destination = await _services(root, 'restored');
  final module = destination.publications;
  final book = publicationReaderBook(
    digest,
    format,
    holding.edition.title,
    holding.edition.author,
  );
  final preview = await module.workflow.previewWork(
    PublicationLocalDocument.external(target),
    module.output.backup,
  );
  expect(preview.original.filename, name);
  expect(preview.original.digest, digest);
  expect(preview.original.format, format.name);
  expect(preview.creativeCopies, 1);
  expect(preview.alreadyInLibrary, isFalse);
  expect(await module.library.holdings(), isEmpty);

  final intact = await target.readAsBytes();
  final damaged = [...intact];
  damaged[damaged.length - 1] ^= 1;
  await target.writeAsBytes(damaged);
  await expectLater(
    module.workflow.restoreWork(preview, module.output.backup),
    throwsFormatException,
  );
  expect(await module.library.holdings(), isEmpty);
  expect(await module.space.managedFile(digest, format).exists(), isFalse);
  expect((await module.space.usage()).reserved, 0);

  await target.writeAsBytes(intact);
  expect(
    await module.workflow.restoreWork(preview, module.output.backup),
    digest,
  );
  final imported = (await module.library.holdings()).single;
  final opened = await module.library.open(imported, CancellationToken());
  try {
    expect(await opened.file.readAsBytes(), bytes);
    expect(await module.library.originalFilename(imported, opened), name);
    expect(opened.admission.chapters, isNotEmpty);
    if (format.isKindle) {
      expect(opened.admission.richSections, isNotEmpty);
    }
  } finally {
    await module.space.unlease(opened.lease);
  }
  expect(await module.reading.position(book, () => true), _position);
  expect(
    (await module.reading.notes(book, null, () => true)).single.text,
    '离线笔记',
  );
  expect(
    await destination.books.store.readBookValue(
      book,
      BookCreativeDrafts.storageKey(book),
    ),
    _drafts,
  );
  final duplicate = await module.workflow.previewWork(
    PublicationLocalDocument.external(target),
    module.output.backup,
  );
  expect(duplicate.alreadyInLibrary, isTrue);
  expect(
    await module.workflow.restoreWork(duplicate, module.output.backup),
    digest,
  );
  expect(await module.library.holdings(), hasLength(1));
  expect(await module.reading.notes(book, null, () => true), hasLength(1));
}

Future<void> _rejectPosition() async {
  final root = await _testRoot();
  final original = await File(
    '${root.path}/original.MOBI',
  ).writeAsBytes(sampleKindle());
  final source = await _services(root, 'source');
  final holding = await _seed(source, original);
  final metadata = await source.publications.output.backup.encodeWork(holding);
  final position = encodeRichPosition(_position)..['index'] = 3999;
  metadata['positions'] = {holding.digest: position};
  final target = File('${root.path}/invalid.zpwork');
  await PublicationWorkFile.write(
    target: target,
    source: original,
    check: () {},
    original: BookOriginal(
      filename: 'original.MOBI',
      extension: '.MOBI',
      format: 'mobi',
      bytes: holding.bytes,
      digest: holding.digest,
    ),
    backup: metadata,
    drafts: _drafts,
  );
  await source.close();
  final destination = await _services(root, 'restored');
  final module = destination.publications;
  final book = publicationReaderBook(
    holding.digest,
    holding.format,
    holding.edition.title,
    holding.edition.author,
  );
  final preview = await module.workflow.previewWork(
    PublicationLocalDocument.external(target),
    module.output.backup,
  );
  await expectLater(
    module.workflow.restoreWork(preview, module.output.backup),
    throwsFormatException,
  );
  expect(await module.library.holdings(), isEmpty);
  expect(
    await module.space.managedFile(holding.digest, holding.format).exists(),
    isFalse,
  );
  expect(
    await destination.books.store.readBookValue(
      book,
      BookCreativeDrafts.storageKey(book),
    ),
    isNull,
  );
  expect((await module.space.usage()).reserved, 0);
}

Future<void> _lowSpace() async {
  final root = await _testRoot();
  final source = await _services(root, 'source');
  final original = await File(
    '${root.path}/源作品.AZW3',
  ).writeAsBytes(sampleKindle(kf8: true));
  final holding = await _seed(source, original);
  final target = File('${root.path}/quota.zpwork');
  await _exportFixture(source, holding, target);
  await source.close();
  final destination = await _services(root, 'restored');
  final local = await File(
    '${root.path}/library.MOBI',
  ).writeAsBytes(sampleKindle());
  final existing = await _seed(destination, local);
  final module = destination.publications;
  const quota = 64 << 20;
  await module.space.setLimit(quota);
  final reservedOwner = newPublicationId();
  final pending = quota - existing.bytes - holding.bytes + 1;
  await module.space.reserve(reservedOwner, pending);
  final work = await module.workflow.previewWork(
    PublicationLocalDocument.external(target),
    module.output.backup,
  );
  await expectLater(
    module.workflow.restoreWork(work, module.output.backup),
    throwsA(
      isA<PublicationFailure>().having(
        (failure) => failure.problem,
        'problem',
        PublicationProblem.space,
      ),
    ),
  );
  expect((await module.library.holdings()).single.digest, existing.digest);
  expect(
    await module.space
        .managedFile(existing.digest, existing.format)
        .readAsBytes(),
    await local.readAsBytes(),
  );
  expect((await module.space.usage()).reserved, pending);
  await module.space.release(reservedOwner);
  expect(
    await module.workflow.restoreWork(work, module.output.backup),
    holding.digest,
  );
}

Future<void> _recoverInterrupted() async {
  final root = await _testRoot();
  final bytes = sampleKindle();
  final original = sha256.convert(bytes).toString();
  final initial = await _services(root, 'restored');
  final module = initial.publications;
  await module.store.initialize();
  final owner = newPublicationId();
  final lingering = module.space.managedFile(original, PublicationFormat.mobi);
  await lingering.parent.create(recursive: true);
  await lingering.writeAsBytes(bytes);
  await module.space.reserve(owner, bytes.length, used: bytes.length);
  await module.store.db.write(
    'INSERT INTO publication_imports VALUES(?,?,?,?)',
    [owner, original, 'mobi', 'book.mobi'],
  );
  await initial.close();

  final reopened = await _services(root, 'restored');
  final library = reopened.publications;
  await library.workflow.initialize();
  expect(await lingering.exists(), isFalse);
  expect(await library.space.taskDirectory(owner).exists(), isFalse);
  expect(
    await library.store.db.rows('SELECT owner FROM publication_imports'),
    isEmpty,
  );
  expect((await library.space.usage()).used, 0);
  expect(await library.library.holdings(), isEmpty);
}

Future<void> _shelfActions(WidgetTester tester) async {
  final source = MobileAppFixture();
  await tester.runAsync(source.initialize);
  addTearDown(() => source.finish(tester));
  final archive = File('${source.directory.path}/作品测试.zpwork');
  await tester.runAsync(() async {
    final original = await File(
      '${source.directory.path}/原书.AZW3',
    ).writeAsBytes(sampleKindle(kf8: true));
    await _seed(source.services, original);
  });
  final picker = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _WorkPicker(archive.path);
  addTearDown(() => FileSelectorPlatform.instance = picker);
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(paths, (_) async => source.directory.path);
  addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
  await tester.pumpWidget(_shelf(source.services));
  final actions = find.byTooltip('图书操作');
  await source.waitFor(
    tester,
    () => actions.hitTestable().evaluate().isNotEmpty,
  );
  await tester.tap(actions);
  await tester.pumpAndSettle();
  await tester.tap(find.text('备份作品包'));
  await source.waitFor(tester, () => find.text('已保存作品包').evaluate().isNotEmpty);
  await tester.pumpWidget(const SizedBox.shrink());

  final restored = MobileAppFixture();
  await tester.runAsync(restored.initialize);
  addTearDown(() => restored.finish(tester));
  await tester.pumpWidget(_shelf(restored.services));
  final open = find.text('本地导入');
  await restored.waitFor(
    tester,
    () => open.hitTestable().evaluate().isNotEmpty,
  );
  await tester.tap(open);
  final confirm = find.widgetWithText(FilledButton, '恢复作品');
  await restored.waitFor(tester, () => confirm.evaluate().isNotEmpty);
  expect(find.text('原书.AZW3'), findsOneWidget);
  await tester.tap(find.text('取消'));
  await tester.pumpAndSettle();
  expect(
    await tester.runAsync(restored.services.publications.library.holdings),
    isEmpty,
  );
  await tester.tap(open);
  await restored.waitFor(tester, () => confirm.evaluate().isNotEmpty);
  await tester.tap(confirm);
  await restored.waitFor(
    tester,
    () => find.text('图书已入库').evaluate().isNotEmpty,
  );
  final items = await tester.runAsync(
    restored.services.publications.library.holdings,
  );
  expect(items, hasLength(1));
  expect(items!.single.format, PublicationFormat.azw3);
  expect(tester.takeException(), isNull);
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

List<int> _publicationEpub() {
  final signature = 'application/epub+zip'.codeUnits;
  final archive = ZipDecoder().decodeBytes(sampleEpub(paragraphs: 2));
  final conforming = Archive()
    ..addFile(ArchiveFile.noCompress('mimetype', signature.length, signature));
  for (final entry in archive) {
    conforming.addFile(entry);
  }
  return ZipEncoder().encode(conforming);
}

Future<Directory> _testRoot() async {
  final root = await Directory.systemTemp.createTemp('publication-work-');
  addTearDown(() => root.delete(recursive: true));
  return root;
}

Future<AppServices> _services(Directory root, String name) async {
  final directory = await Directory('${root.path}/$name').create();
  final services = AppServices.scoped(
    directory,
    AppDatabase(File('${directory.path}/library.sqlite')),
  );
  addTearDown(services.close);
  await services.settings.load();
  await services.supervision.load();
  return services;
}

Future<PublicationHolding> _seed(AppServices services, File file) async {
  final module = services.publications;
  final digest = await module.workflow.importLocal(file);
  final holding = (await module.library.holdings()).single;
  final opened = await module.library.open(holding, CancellationToken());
  try {
    expect(holding.digest, digest);
    final access = module.reading.access(
      opened.book,
      publicationReaderChapters(opened.book, opened.admission.chapters),
      opened.allowed,
      opened.admission.hasText,
      null,
    );
    await access.savePosition(_position);
    await access.addNote(
      (index: 0, fraction: .42, sourceOffset: null, pdfAnchor: null),
      '离线摘录',
      '离线笔记',
    );
    await services.books.store.writeBookValue(
      opened.book,
      BookCreativeDrafts.storageKey(opened.book),
      _drafts,
    );
  } finally {
    await module.space.unlease(opened.lease);
  }
  return holding;
}

Future<void> _exportFixture(
  AppServices services,
  PublicationHolding holding,
  File file,
) async {
  const channel = MethodChannel('test/publication_work_package');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    final args = call.arguments as Map;
    switch (call.method) {
      case 'chooseProtectedBookExport':
        expect(args['mime'], 'application/octet-stream');
        expect(args['name'], '源作品.zpwork');
        return true;
      case 'writeProtectedBookExport':
        await File(args['path'] as String).copy(file.path);
        return null;
      case 'finishProtectedBookExport':
        return args['commit'] == true;
      default:
        fail('Unexpected export call ${call.method}');
    }
  });
  try {
    final module = services.publications;
    await PublicationOutput(
      module.library,
      module.output.backup,
      exporter: ProtectedBookExport(
        android: true,
        channel: channel,
        temporaryDirectory: () async => services.root,
      ),
    ).exportWork(holding);
  } finally {
    messenger.setMockMethodCallHandler(channel, null);
  }
}

final class _WorkPicker extends FileSelectorPlatform {
  _WorkPicker(this.path);
  final String path;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile(path);

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async => FileSaveLocation(path);
}

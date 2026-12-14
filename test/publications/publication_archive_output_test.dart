import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/data/epub_source.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/publications/application/publication_library.dart';
import 'package:zero_player/features/publications/application/publication_output.dart';
import 'package:zero_player/features/publications/application/publication_workflow.dart';
import 'package:zero_player/features/publications/data/publication_store.dart';
import 'package:zero_player/features/publications/data/publication_work_archive.dart';
import 'package:zero_player/features/publications/data/publication_work_file.dart';
import 'package:zero_player/features/publications/data/publication_zip.dart';
import 'package:zero_player/features/publications/domain/acquisition_task.dart';
import 'package:zero_player/features/publications/domain/publication.dart';
import 'package:zero_player/features/publications/domain/publication_library.dart';
import 'package:zero_player/features/publications/presentation/publications_page.dart';

import '../../test_support/local_book_fixtures.dart';
import '../../test_support/mobile_app_fixture.dart';

const _zipName = '原始书包.ZIP';
const _memberName = '其中一本.AZW';
const _memberPath = 'folder/$_memberName';
const _workName = '其中一本.zpwork';
const _archiveBranch = '离线校订';
const _archiveFact = '续读时保留原始资料。';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'download tasks save the original ZIP separately from a member',
    _saveBothFiles,
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
  test(
    'replacing the retained file during the desktop picker does not publish it',
    _copyAfterChange,
    skip: !Platform.isWindows,
  );
  test(
    'Android ZIP export carries the bound task id and file identity',
    _androidHandoff,
  );
  test(
    'ZIP works reject mismatched members, short space and conflicting originals',
    _archiveValidation,
    skip: !Platform.isWindows,
  );
  test(
    'a ZIP work restores both originals after the download source is gone',
    _restoreSavedArchive,
    skip: !Platform.isWindows,
  );
  test(
    'a Kindle edition in a ZIP work restores both originals and locked history after a quota failure',
    () => _restoreSavedArchive(withEdition: true),
    skip: !Platform.isWindows,
  );
  test(
    'an encrypted ZIP work verifies the member and rolls back wrong passwords',
    _restoreEncryptedArchive,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'local ZIP import lets the reader keep the original from the member picker',
    _retainLocalZip,
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}

Future<void> _retainLocalZip(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  final member = sampleKindle();
  final bytes = ZipEncoder().encode(
    Archive()..addFile(ArchiveFile(_memberPath, member.length, member)),
  );
  final zip = File('${fixture.directory.path}/$_zipName');
  await tester.runAsync(() => zip.writeAsBytes(bytes));
  final picker = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _LocalPicker(
    fixture.directory,
    selection: zip,
  );
  addTearDown(() => FileSelectorPlatform.instance = picker);
  final services = fixture.services;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: PublicationsPage(
          module: services.publications,
          books: services.books,
          platform: services.platform,
          entry: PublicationPageEntry.library,
        ),
      ),
    ),
  );
  await _waitFor(tester, find.text('本地导入'));
  await tester.tap(find.text('本地导入'));
  final keep = find.widgetWithText(CheckboxListTile, '保留 ZIP 原包').hitTestable();
  await _waitFor(tester, keep);
  await tester.tap(keep);
  await tester.pump();
  expect(tester.widget<CheckboxListTile>(keep).value, isTrue);
  final selected = find.textContaining(_memberPath).hitTestable();
  await _waitFor(tester, selected);
  await tester.tap(selected);
  final message = find.descendant(
    of: find.byType(SnackBar),
    matching: find.byType(Text),
  );
  await _waitFor(tester, message);
  expect(tester.widget<Text>(message).data, '图书已入库');
  await _waitFor(tester, find.byTooltip('图书操作'));
  final module = services.publications;
  final holdings = await tester.runAsync(module.library.holdings);
  expect(holdings, hasLength(1));
  final kept = holdings!.single;
  expect(kept.hasWorkArchive, isTrue);
  final originalOwner = module.library.workArchives.owner(kept.id);
  expect(module.workflow.transfer.part(originalOwner).readAsBytesSync(), bytes);
  expect(
    module.space.managedFile(kept.digest, kept.format).readAsBytesSync(),
    member,
  );
}

Future<void> _saveBothFiles(WidgetTester tester) async {
  final fixture = (await tester.runAsync(
    () => _ArchiveFixture.download(tester: tester),
  ))!;
  final module = fixture.services.publications;
  final picker = FileSelectorPlatform.instance;
  FileSelectorPlatform.instance = _LocalPicker(fixture.root);
  addTearDown(() => FileSelectorPlatform.instance = picker);
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(paths, (_) async => fixture.root.path);
  addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
  await tester.pumpWidget(
    ProviderScope(
      overrides: [servicesProvider.overrideWithValue(fixture.services)],
      child: MaterialApp(
        home: Scaffold(
          body: PublicationsPage(
            module: module,
            books: fixture.services.books,
            platform: fixture.services.platform,
            entry: PublicationPageEntry.tasks,
          ),
        ),
      ),
    ),
  );
  final archiveTask = find.text('Local test archive');
  await _waitFor(tester, archiveTask);
  await tester.tap(archiveTask);
  await tester.pumpAndSettle();
  final export = find.text('另存下载原 ZIP');
  await _waitFor(tester, export);
  await tester.ensureVisible(export);
  await tester.tap(export);
  await _waitFor(tester, find.text('已另存下载原 ZIP'));
  await tester.runAsync(() async {
    final raw = File('${fixture.root.path}/$_zipName');
    final holding = (await module.library.holdings()).single;
    await module.output.exportBook(holding);
    final member = File('${fixture.root.path}/$_memberName');
    expect(await raw.readAsBytes(), fixture.zip);
    expect(await member.readAsBytes(), fixture.member);
    expect(
      sha256.convert(await raw.readAsBytes()).toString(),
      fixture.task.archiveEvidence!.digest,
    );
    expect(
      sha256.convert(await member.readAsBytes()).toString(),
      holding.digest,
    );
    expect(await module.output.backup.encode(), isNot(contains(_zipName)));
  });
  ScaffoldMessenger.of(
    tester.element(find.byType(Scaffold)),
  ).hideCurrentSnackBar();
  await tester.pumpAndSettle();
  final backup = find.text('备份 ZIP 作品包');
  await tester.ensureVisible(backup);
  await tester.tap(backup);
  await _waitFor(tester, find.text('已保存 ZIP 作品包'));
  expect(File('${fixture.root.path}/$_workName').existsSync(), isTrue);
  await tester.pumpWidget(const SizedBox.shrink());
}

Future<void> _restoreSavedArchive({bool withEdition = false}) async {
  final fixture = await _ArchiveFixture.download();
  final source = fixture.services.publications;
  final holding = (await source.library.holdings()).single;
  if (withEdition) await _seedKindleArchiveEdition(source.library, holding);
  final work = File('${fixture.root.path}/$_workName');
  await source.workflow.exportRetainedWork(
    fixture.task,
    _fileOutput(fixture.services, work, _workName),
  );
  await source.workflow.deleteRetainedArchive(fixture.task);
  await source.library.deleteFile(holding);
  expect(
    await source.workflow.transfer.part(fixture.task.id).exists(),
    isFalse,
  );
  final restored = await _emptyLibrary(fixture.root);
  final module = restored.publications;
  final preview = await module.workflow.previewWork(
    PublicationLocalDocument.external(work),
    module.output.backup,
  );
  expect(preview.original.filename, _memberName);
  expect(preview.archive?.original.filename, _zipName);
  expect(preview.archive?.memberPath, _memberPath);
  if (withEdition) {
    expect(preview.branches, 1);
    expect(preview.revisions, 3);
    await _expectKindleArchiveQuotaRollback(
      restored,
      preview,
      fixture.member.length + fixture.zip.length,
    );
  }
  await module.workflow.restoreWork(preview, module.output.backup);
  final result = (await module.library.holdings()).single;
  expect(result.hasWorkArchive, isTrue);
  expect(result.edition.page, isNull);
  expect(await module.store.tasks(), isEmpty);
  await restored.close();

  final reopened = await _emptyLibrary(fixture.root);
  final library = reopened.publications;
  await library.workflow.initialize();
  expect(
    (await library.space.usage()).used,
    fixture.zip.length + fixture.member.length,
  );
  final opened = await library.library.open(result, CancellationToken());
  try {
    expect(await opened.file.readAsBytes(), fixture.member);
    expect(await library.library.originalFilename(result, opened), _memberName);
    expect(opened.admission.chapters, isNotEmpty);
    if (withEdition) {
      await _verifyKindleArchiveEdition(library.library.editionsFor(opened));
    }
  } finally {
    await library.space.unlease(opened.lease);
  }
  final destination = File('${fixture.root.path}/restored/$_zipName');
  final output = _fileOutput(reopened, destination, _zipName);
  await output.exportStoredArchive(result);
  expect(await destination.readAsBytes(), fixture.zip);
  expect(
    (await PublicationZip.inspect(destination)).map((entry) => entry.path),
    unorderedEquals([_memberPath, 'other/未选择.AZW3']),
  );
  expect(await library.output.backup.encode(), isNot(contains(_zipName)));
  final repeated = await library.workflow.previewWork(
    PublicationLocalDocument.external(work),
    library.output.backup,
  );
  expect(repeated.alreadyInLibrary, isTrue);
  await library.workflow.restoreWork(repeated, library.output.backup);
  if (withEdition) {
    final book = await library.library.open(result, CancellationToken());
    try {
      await _verifyKindleArchiveEdition(library.library.editionsFor(book));
    } finally {
      await library.space.unlease(book.lease);
    }
  }
  expect(
    (await library.space.usage()).used,
    fixture.zip.length + fixture.member.length,
  );
  await library.library.removeWorkArchive(result);
  expect((await library.library.holdings()).single.hasWorkArchive, isFalse);
  expect((await library.space.usage()).used, fixture.member.length);
}

Future<void> _seedKindleArchiveEdition(
  PublicationLibrary library,
  PublicationHolding holding,
) async {
  final token = CancellationToken();
  final opened = await library.open(holding, token);
  try {
    final chapter = opened.admission.richSections!.first;
    final displayed = EpubSource.canonicalText(chapter.html);
    const quote = '电子书格式测试正文';
    final start = displayed.indexOf(quote);
    expect(start, isNonNegative);
    final session = library.editionsFor(opened);
    final edited = await session.adopt(
      (
        section: 0,
        displayed: displayed,
        quote: quote,
        start: start,
        end: start + quote.length,
        replacement: '调整后的电子书正文',
      ),
      newName: _archiveBranch,
      visible: token.check,
    );
    final noted = await session.saveStory(
      edited.named(_archiveBranch),
      0,
      const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '原始资料',
        property: '读回方式',
        content: _archiveFact,
      ),
      visible: token.check,
    );
    final branch = noted.named(_archiveBranch);
    final fact = noted.view(branch.head).facts.values.single.entry;
    await session.saveStory(
      branch,
      0,
      fact,
      expected: fact.digest,
      locked: true,
      visible: token.check,
    );
  } finally {
    await library.space.unlease(opened.lease);
  }
}

Future<void> _expectKindleArchiveQuotaRollback(
  AppServices services,
  PublicationWorkPreview preview,
  int bytes,
) async {
  final module = services.publications;
  const quota = 64 << 20;
  await module.space.setLimit(quota);
  final owner = newPublicationId();
  final reserved = quota - bytes + 1;
  await module.space.reserve(owner, reserved);
  try {
    await expectLater(
      module.workflow.restoreWork(preview, module.output.backup),
      throwsA(
        isA<PublicationFailure>().having(
          (error) => error.problem,
          'problem',
          PublicationProblem.space,
        ),
      ),
    );
    expect(await module.library.holdings(), isEmpty);
    expect((await module.space.usage()).used, 0);
    expect((await module.space.usage()).reserved, reserved);
  } finally {
    await module.space.release(owner);
  }
}

Future<void> _verifyKindleArchiveEdition(
  PublicationEditionSession session,
) async {
  final history = await session.history();
  final head = history.named(_archiveBranch).head!;
  expect(history.revisions, hasLength(3));
  final fact = history.view(head).facts.values.single.entry;
  expect(fact.content, _archiveFact);
  expect(fact.locked, isTrue);
  final edition = await session.build(head, () {});
  expect(edition.richSections!.first.text, contains('调整后的电子书正文'));
}

Future<void> _restoreEncryptedArchive() async {
  final fixture = MobileAppFixture();
  await fixture.initialize();
  addTearDown(fixture.dispose);
  const password = 'synthetic-assurance-passphrase';
  final member = sampleKindle();
  final zip = ZipEncoder(
    password: password,
  ).encode(Archive()..addFile(ArchiveFile(_memberPath, member.length, member)));
  final original = await File(
    '${fixture.directory.path}/$_zipName',
  ).writeAsBytes(zip);
  final entry = (await PublicationZip.inspect(original)).single;
  expect(entry.encrypted, isTrue);
  final source = fixture.services.publications;
  await source.workflow.importLocalWithArchive(
    PublicationLocalDocument.external(original),
    entry,
    zipPassword: password,
  );
  final holding = (await source.library.holdings()).single;
  final work = File('${fixture.directory.path}/$_workName');
  await _fileOutput(fixture.services, work, _workName).exportWork(holding);
  expect(
    String.fromCharCodes(await work.readAsBytes()),
    isNot(contains(password)),
  );
  await original.delete();
  await source.library.removeWorkArchive(holding);
  await source.library.deleteFile(holding);
  await fixture.services.close();

  final restored = await _emptyLibrary(fixture.directory);
  final target = restored.publications;
  final backup = target.output.backup;
  final preview = await target.workflow.previewWork(
    PublicationLocalDocument.external(work),
    backup,
  );
  expect(preview.archive?.encrypted, isTrue);
  expect(preview.archive?.original.digest, sha256.convert(zip).toString());
  for (final unavailable in [null, 'wrong-fixture-password']) {
    await expectLater(
      target.workflow.restoreWork(preview, backup, zipPassword: unavailable),
      throwsA(
        isA<PublicationFailure>().having(
          (error) => error.problem,
          'problem',
          PublicationProblem.zipPassword,
        ),
      ),
    );
    expect(await target.library.holdings(), isEmpty);
    expect((await target.space.usage()).reserved, 0);
  }
  await target.workflow.restoreWork(preview, backup, zipPassword: password);
  final accepted = (await target.library.holdings()).single;
  final output = File('${restored.root.path}/$_zipName');
  await _fileOutput(restored, output, _zipName).exportStoredArchive(accepted);
  expect(await output.readAsBytes(), zip);
  final opened = await target.library.open(accepted, CancellationToken());
  try {
    expect(await opened.file.readAsBytes(), member);
  } finally {
    await target.space.unlease(opened.lease);
  }
}

Future<void> _archiveValidation() async {
  final fixture = await _ArchiveFixture.download();
  final source = fixture.services.publications;
  final target = File('${fixture.root.path}/$_workName');
  await source.workflow.exportRetainedWork(
    fixture.task,
    _fileOutput(fixture.services, target, _workName),
  );
  final retained = await PublicationWorkFile.read(
    target,
    CancellationToken(),
    () {},
  );
  final restored = await _emptyLibrary(fixture.root);
  final module = restored.publications;
  Future<PublicationWorkPreview> preview(File file) =>
      module.workflow.previewWork(
        PublicationLocalDocument.external(file),
        module.output.backup,
      );
  Future<String> restore(PublicationWorkPreview work) =>
      module.workflow.restoreWork(work, module.output.backup);

  final wrong = sampleKindle()..[0] = 1;
  final forged = await _alternateWork(
    fixture.root,
    retained,
    fixture.member,
    wrong,
  );
  await expectLater(restore(await preview(forged)), throwsFormatException);
  expect(await module.library.holdings(), isEmpty);
  expect((await module.space.usage()).used, 0);

  final intact = await preview(target);
  final original = await target.readAsBytes();
  final damaged = [...original];
  damaged[damaged.length - 1] ^= 1;
  await target.writeAsBytes(damaged);
  await expectLater(restore(intact), throwsFormatException);
  expect((await module.space.usage()).reserved, 0);
  await target.writeAsBytes(original);

  const quota = 64 << 20;
  await module.space.setLimit(quota);
  final reservation = newPublicationId();
  await module.space.reserve(reservation, quota - fixture.member.length);
  await expectLater(
    restore(intact),
    throwsA(
      isA<PublicationFailure>().having(
        (error) => error.problem,
        'problem',
        PublicationProblem.space,
      ),
    ),
  );
  expect(await module.library.holdings(), isEmpty);
  await module.space.release(reservation);
  await restore(intact);

  final conflict = await _alternateWork(
    fixture.root,
    retained,
    fixture.member,
    fixture.member,
  );
  final conflicting = await preview(conflict);
  expect(conflicting.archiveConflict, isTrue);
  await expectLater(restore(conflicting), throwsFormatException);
  expect((await module.library.holdings()).single.hasWorkArchive, isTrue);
  expect(
    (await module.space.usage()).used,
    fixture.zip.length + fixture.member.length,
  );
}

Future<File> _alternateWork(
  Directory root,
  PublicationWorkFile template,
  List<int> member,
  List<int> archivedMember,
) async {
  final zip = ZipEncoder().encode(
    Archive()..addFile(
      ArchiveFile(_memberPath, archivedMember.length, archivedMember),
    ),
  );
  final archive = await File('${root.path}/alternate.ZIP').writeAsBytes(zip);
  final source = await File('${root.path}/$_memberName').writeAsBytes(member);
  final target = File('${root.path}/alternate.zpwork');
  final reference = PublicationWorkArchive.fromSelection(
    (
      name: 'alternate.ZIP',
      digest: sha256.convert(zip).toString(),
      bytes: zip.length,
    ),
    (
      path: _memberPath,
      format: PublicationFormat.azw,
      bytes: archivedMember.length,
      encrypted: false,
    ),
  );
  await PublicationWorkFile.write(
    target: target,
    source: source,
    original: template.original,
    backup: template.backup,
    drafts: template.drafts,
    archive: (file: archive, reference: reference),
    check: () {},
  );
  return target;
}

Future<AppServices> _emptyLibrary(Directory root) async {
  final directory = await Directory('${root.path}/restored').create();
  final services = AppServices.scoped(
    directory,
    AppDatabase(File('${directory.path}/library.sqlite')),
  );
  addTearDown(services.close);
  await services.settings.load();
  await services.supervision.load();
  return services;
}

PublicationOutput _fileOutput(AppServices services, File target, String name) =>
    PublicationOutput(
      services.publications.library,
      services.publications.output.backup,
      exporter: ProtectedBookExport(
        android: false,
        chooseLocation: (chosen) async {
          expect(chosen, name);
          return target.path;
        },
        temporaryDirectory: () async => target.parent,
      ),
    );

Future<void> _waitFor(WidgetTester tester, Finder target) async {
  for (var i = 0; i < 300 && target.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  expect(target, findsOneWidget);
}

Future<void> _copyAfterChange() async {
  final fixture = await _ArchiveFixture.download();
  final module = fixture.services.publications;
  final destination = File('${fixture.root.path}/failed.zip');
  final file = module.workflow.transfer.part(fixture.task.id);
  final output = PublicationOutput(
    module.library,
    module.output.backup,
    exporter: ProtectedBookExport(
      android: false,
      chooseLocation: (_) async {
        final changed = [...fixture.zip];
        changed[7] ^= 1;
        await file.writeAsBytes(changed);
        return destination.path;
      },
    ),
  );
  await expectLater(
    module.workflow.exportRetainedArchive(fixture.task, output),
    throwsFormatException,
  );
  expect(await destination.exists(), isFalse);
  expect(
    await fixture.root
        .list()
        .where((item) => item.path.contains('.zero-book-export-'))
        .toList(),
    isEmpty,
  );
  await file.writeAsBytes(fixture.zip);
  await module.workflow.deleteRetainedArchive(fixture.task);
  expect((await module.store.task(fixture.task.id))!.archiveEvidence, isNull);
}

Future<void> _androidHandoff() async {
  final fixture = await _ArchiveFixture.download();
  final module = fixture.services.publications;
  const channel = MethodChannel('test/publication_archive_output');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];
  messenger.setMockMethodCallHandler(channel, (call) async {
    calls.add(call.method);
    final arguments = call.arguments as Map;
    switch (call.method) {
      case 'chooseProtectedBookExport':
        expect(arguments['name'], _zipName);
        expect(arguments['mime'], 'application/zip');
        expect(arguments['publicationId'], fixture.task.id);
        expect(arguments['publicationLegacy'], isFalse);
        return true;
      case 'writeProtectedBookExport':
        expect(arguments['expectedBytes'], fixture.zip.length);
        expect(
          arguments['expectedDigest'],
          sha256.convert(fixture.zip).toString(),
        );
        expect(
          arguments['path'],
          module.workflow.transfer.part(fixture.task.id).path,
        );
        return null;
      case 'finishProtectedBookExport':
        expect(arguments['commit'], isTrue);
        return true;
      default:
        fail('Unexpected export call ${call.method}');
    }
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  await module.workflow.exportRetainedArchive(
    fixture.task,
    PublicationOutput(
      module.library,
      module.output.backup,
      exporter: ProtectedBookExport(android: true, channel: channel),
    ),
  );
  expect(calls, [
    'chooseProtectedBookExport',
    'writeProtectedBookExport',
    'finishProtectedBookExport',
  ]);
}

final class _ArchiveFixture {
  const _ArchiveFixture(
    this.root,
    this.services,
    this.task,
    this.zip,
    this.member,
  );
  final Directory root;
  final AppServices services;
  final AcquisitionTask task;
  final List<int> zip, member;

  static Future<_ArchiveFixture> download({WidgetTester? tester}) =>
      HttpOverrides.runZoned(
        () => _download(tester),
        createHttpClient: _LoopbackHttp().createHttpClient,
      );

  static Future<_ArchiveFixture> _download(WidgetTester? tester) async {
    final root = await Directory.systemTemp.createTemp(
      'publication-zip-export-',
    );
    addTearDown(() => root.delete(recursive: true));
    final database = File('${root.path}/library.sqlite');
    Future<AppServices> open() async {
      final services = AppServices.scoped(
        root,
        AppDatabase(database),
        allowPrivateNetworks: true,
      );
      await services.settings.load();
      await services.supervision.load();
      return services;
    }

    final member = sampleKindle();
    final other = sampleKindle(kf8: true);
    final zip = ZipEncoder().encode(
      Archive()
        ..addFile(ArchiveFile(_memberPath, member.length, member))
        ..addFile(ArchiveFile('other/未选择.AZW3', other.length, other)),
    );
    final first = await open();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final String id;
    try {
      server.listen((request) async {
        request.response
          ..headers.contentType = ContentType('application', 'zip')
          ..headers.set(
            'content-disposition',
            "attachment; filename=fallback.zip; filename*=UTF-8''${Uri.encodeComponent(_zipName)}",
          )
          ..contentLength = zip.length
          ..add(zip);
        await request.response.close();
      });
      id = await _downloadAndRetain(first, server.port);
    } finally {
      await server.close(force: true);
      await first.close();
    }
    final reopened = await open();
    addTearDown(() async {
      if (tester == null) {
        await reopened.close();
      } else {
        await tester.pumpWidget(const SizedBox.shrink());
        await waitForAppShutdown(tester, reopened);
      }
    });
    final task = (await reopened.publications.store.task(id))!;
    expect(task.retainedArchive, isTrue);
    expect(task.archiveEvidence, (
      digest: sha256.convert(zip).toString(),
      bytes: zip.length,
      name: _zipName,
    ));
    return _ArchiveFixture(root, reopened, task, zip, member);
  }

  static Future<String> _downloadAndRetain(
    AppServices services,
    int port,
  ) async {
    final module = services.publications;
    final edition = PublicationEdition(
      id: publicationId('retained ZIP fixture'),
      title: 'Local test archive',
      candidates: [
        AcquisitionCandidate(
          source: 'manual',
          link: Uri.parse('http://127.0.0.1:$port/file'),
          format: PublicationFormat.zip,
        ),
      ],
    );
    final id = await module.workflow.add(edition, PublicationFormat.zip);
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    var task = (await module.store.task(id))!;
    while (task.state != AcquisitionState.downloaded &&
        task.problem == null &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      task = (await module.store.task(id))!;
    }
    expect(task.state, AcquisitionState.downloaded, reason: '${task.problem}');
    final entry = (await module.workflow.downloadedEntries(
      task,
    )).singleWhere((entry) => entry.path == _memberPath);
    await module.workflow.finish(task, entry: entry, retainArchive: true);
    return id;
  }
}

final class _LoopbackHttp extends HttpOverrides {}

final class _LocalPicker extends FileSelectorPlatform {
  _LocalPicker(this.root, {this.selection});
  final Directory root;
  final File? selection;

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => selection == null ? null : XFile(selection!.path);

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    final name = options.suggestedName;
    expect(name, anyOf(_zipName, _memberName, _workName));
    return FileSaveLocation('${root.path}/$name');
  }
}

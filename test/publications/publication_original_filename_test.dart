import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/publications/application/publication_output.dart';
import 'package:zero_player/features/publications/data/publication_zip.dart';
import 'package:zero_player/features/publications/domain/publication.dart';

import '../../test_support/local_book_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppServices services;

  AppServices open() => AppServices.scoped(
    root,
    AppDatabase(File(p.join(root.path, 'originals.sqlite'))),
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('publication-original-name-');
    services = open();
  });
  tearDown(() async {
    await services.close();
    await root.delete(recursive: true);
  });

  test(
    'original AZW name and bytes survive deduplication and database reopen',
    () async {
      final bytes = sampleKindle();
      const filename = '原件名称.AZW';
      final original = await File(
        p.join(root.path, filename),
      ).writeAsBytes(bytes);
      final alias = await File(
        p.join(root.path, '同一份副本.mobi'),
      ).writeAsBytes(bytes);
      final digest = await services.publications.workflow.importLocal(original);
      expect(await services.publications.workflow.importLocal(alias), digest);
      await original.delete();
      await alias.delete();
      await services.close();
      services = open();

      final module = services.publications;
      final holding = (await module.library.holdings()).single;
      expect(holding.format, PublicationFormat.mobi);
      final destination = File(p.join(root.path, 'export.AZW'));
      final output = PublicationOutput(
        module.library,
        module.output.backup,
        exporter: ProtectedBookExport(
          android: false,
          chooseLocation: (suggested) async {
            expect(suggested, filename);
            return destination.path;
          },
        ),
      );
      await output.exportBook(holding);
      expect(await destination.readAsBytes(), bytes);
      expect(
        sha256.convert(await destination.readAsBytes()).toString(),
        digest,
      );
      expect(await module.output.backup.encode(), isNot(contains(filename)));
    },
    skip: !Platform.isWindows,
  );

  test('a ZIP member retains its own basename and format', () async {
    final bytes = sampleKindle(kf8: true);
    final archive = Archive()
      ..addFile(ArchiveFile('nested/章节原件.AZW3', bytes.length, bytes));
    final zip = await File(
      p.join(root.path, '原始资源.zip'),
    ).writeAsBytes(ZipEncoder().encodeBytes(archive));
    final module = services.publications;
    final entry = (await PublicationZip.inspect(zip)).single;
    final digest = await module.workflow.importLocal(zip, entry: entry);
    final holding = (await module.library.holdings()).single;
    final opened = await module.library.open(holding, CancellationToken());
    try {
      expect(holding.format, PublicationFormat.azw3);
      expect(
        await module.library.originalFilename(holding, opened),
        '章节原件.AZW3',
      );
      expect(
        sha256.convert(await opened.file.readAsBytes()).toString(),
        digest,
      );
      expect(await opened.file.readAsBytes(), bytes);
    } finally {
      await module.space.unlease(opened.lease);
    }
  });

  test(
    'Android export carries the suggested AZW suffix and canonical MOBI source',
    () => _androidAlias(services, root),
  );
}

Future<void> _androidAlias(AppServices services, Directory root) async {
  final bytes = sampleKindle();
  final original = await File(p.join(root.path, '示例.AZW')).writeAsBytes(bytes);
  final module = services.publications;
  final digest = await module.workflow.importLocal(original);
  final holding = (await module.library.holdings()).single;
  const channel = MethodChannel('test/publication_original_export');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final methods = <String>[];
  messenger.setMockMethodCallHandler(channel, (call) async {
    methods.add(call.method);
    final arguments = call.arguments as Map;
    switch (call.method) {
      case 'chooseProtectedBookExport':
        expect(arguments['name'], '示例.AZW');
        expect(arguments['mime'], PublicationFormat.mobi.mimeType);
        expect(
          arguments['publicationTargetMime'],
          PublicationFormat.azw.mimeType,
        );
        expect(arguments['publicationId'], digest);
        expect(arguments['publicationLegacy'], isFalse);
        return true;
      case 'writeProtectedBookExport':
        final file = File(arguments['path'] as String);
        expect(p.basename(file.path), '$digest.mobi');
        expect(await file.readAsBytes(), bytes);
        return null;
      case 'finishProtectedBookExport':
        expect(arguments['commit'], isTrue);
        return true;
      default:
        fail('Unexpected method ${call.method}');
    }
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  await PublicationOutput(
    module.library,
    module.output.backup,
    exporter: ProtectedBookExport(android: true, channel: channel),
  ).exportBook(holding);
  expect(methods, [
    'chooseProtectedBookExport',
    'writeProtectedBookExport',
    'finishProtectedBookExport',
  ]);
}

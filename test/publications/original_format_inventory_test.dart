import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/platform/protected_book_export.dart';
import 'package:zero_player/features/books/domain/book_original.dart';
import 'package:zero_player/features/publications/data/publication_transfer.dart';
import 'package:zero_player/features/publications/data/publication_zip.dart';

import '../../test_support/local_book_fixtures.dart';

/// Fixture inventory, not a modified-version writer or a work package.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'register source names, actual formats and original byte roundtrips',
    () async {
      final root = await Directory.systemTemp.createTemp('original-inventory-');
      addTearDown(() => root.delete(recursive: true));
      final report = <Map<String, Object?>>[];
      for (final (index, source) in _fixtures().entries.indexed) {
        report.addAll(await _roundtrip(root, index, source));
      }
      expect(
        report.firstWhere((row) => row['extension'] == '.AZW')['format'],
        'mobi',
      );
      final evidence = File('build/phase-two-p0/original-formats.json');
      await evidence.parent.create(recursive: true);
      await evidence.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'scope': 'P0 synthetic source identity and protected byte copy only',
          'platform': Platform.operatingSystem,
          'fixtures': report,
          'limitations': [
            'No modified-version writer, work-package restore or device verification.',
            'Kindle and ZIP records are fixture inventory; publication metadata migration is pending.',
          ],
        }),
      );
    },
  );
}

Map<String, List<int>> _fixtures() {
  // sampleEpub omits EPUB's first mimetype entry; register a conforming EPUB.
  final archive = Archive()
    ..addFile(
      ArchiveFile.noCompress(
        'mimetype',
        20,
        ascii.encode('application/epub+zip'),
      ),
    );
  for (final entry in ZipDecoder().decodeBytes(sampleEpub())) {
    archive.addFile(entry);
  }
  final epub = ZipEncoder().encodeBytes(archive);
  final mobi = sampleKindle();
  final zip = ZipEncoder().encodeBytes(
    Archive()
      ..addFile(ArchiveFile('inside/原名.EPUB', epub.length, epub))
      ..addFile(ArchiveFile('inside/第二本.azw', mobi.length, mobi)),
  );
  return {
    '原名.EPUB': epub,
    '多页原名.pdf': samplePdf(secondPageText: 'Second page source text'),
    '无DRM.mobi': mobi,
    '无DRM.AZW': mobi,
    '无DRM.azw3': sampleKindle(kf8: true),
    '下载原包.ZIP': zip,
  };
}

Future<List<Map<String, Object?>>> _roundtrip(
  Directory root,
  int index,
  MapEntry<String, List<int>> source,
) async {
  final external = await File(
    '${root.path}/${source.key}',
  ).writeAsBytes(source.value);
  final detected = (await detectPublicationFormat(external))!;
  final expected = source.key.endsWith('.AZW')
      ? 'mobi'
      : source.key.split('.').last.toLowerCase();
  expect(detected.name, expected);
  final original = BookOriginal(
    filename: source.key,
    extension: '.${source.key.split('.').last}',
    format: detected.name,
    digest: sha256.convert(source.value).toString(),
    bytes: source.value.length,
  );
  expect(BookOriginal.fromJson(original.toJson()).toJson(), original.toJson());
  final retained = await external.copy('${root.path}/retained-$index');
  await external.delete();
  final output = File('${root.path}/recovered-$index${original.extension}');
  await ProtectedBookExport(
    android: false,
    chooseLocation: (name) async {
      expect(name, source.key);
      return output.path;
    },
    temporaryDirectory: () async => root,
  ).saveFile(
    retained,
    original.filename,
    detected.mimeType,
    cancellation: CancellationToken(),
    validate: () {}, // Synthetic fixture, no application authorization.
  );
  expect(
    sha256.convert(await output.readAsBytes()).toString(),
    original.digest,
  );
  expect(await detectPublicationFormat(output), detected);
  return [
    {
      ...original.toJson(),
      'role': detected.name == 'zip' ? 'archive' : 'book',
      'rawCopyAfterSourceDeleted': true,
      'versionWriterVerified': false,
      'retention': 'fixture-managed-copy',
    },
    if (detected.name == 'zip')
      ...await _inspectMembers(root, retained, original),
  ];
}

Future<List<Map<String, Object?>>> _inspectMembers(
  Directory root,
  File retained,
  BookOriginal original,
) async {
  final members = await PublicationZip.inspect(retained);
  expect(members, hasLength(2));
  final report = <Map<String, Object?>>[];
  for (final (memberIndex, member) in members.indexed) {
    final selected = File(
      '${root.path}/member-$memberIndex.${member.format.name}',
    );
    await PublicationZip.extract(
      retained,
      member,
      selected,
      CancellationToken(),
    );
    final bytes = await selected.readAsBytes();
    report.add({
      'filename': member.path.split('/').last,
      'extension': '.${member.path.split('.').last}',
      'format': (await detectPublicationFormat(selected))!.name,
      'sha256': sha256.convert(bytes).toString(),
      'bytes': bytes.length,
      'role': 'archive-member',
      'archiveSha256': original.digest,
      'memberPath': member.path,
      'versionWriterVerified': false,
    });
  }
  return report;
}

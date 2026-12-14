import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kindle_unpack/kindle_unpack.dart' as kindle;
import 'package:zero_player/features/books/data/epub_source.dart';
import 'package:zero_player/features/books/data/kindle_text_revision.dart';
import 'package:zero_player/features/books/data/rich_book.dart';
import 'package:zero_player/features/books/domain/rich_work_history.dart';

import '../../test_support/local_book_fixtures.dart';

void main() {
  test(
    'preserves the three-byte zero alignment record in an edited MOBI',
    () async {
      final source = _withAuxiliaryRecord([0, 0, 0]);
      final patch = _firstChapterPatch(source);
      expect(await verifyKindleEditionPatches(source, [patch]), 2);
      final edited = await buildKindleEdition(source, [patch]);
      expect(edited.changed.single, contains('更长的替换文字'));
      expect(edited.sections.last, readKindleBook(source).sections.last);
      expect(kindle.PdbFile.parse(edited.bytes).records.last.data, [0, 0, 0]);
    },
  );

  test('rejects an unrecognized nonzero short auxiliary record', () async {
    final source = _withAuxiliaryRecord([0, 0, 1]);
    await expectLater(
      verifyKindleEditionPatches(source, [_firstChapterPatch(source)]),
      throwsFormatException,
    );
  });

  test(
    'classic MOBI names sections at their indexed UTF-8 positions',
    () async {
      final source = sampleMobiWithDirectory();
      final original = readKindleBook(source);
      expect(original.sections.map((section) => section.title), [
        '前言',
        '目录提供的章名',
      ]);
      final edit = RichWorkPatch.fromEdit((
        section: 0,
        displayed: EpubSource.canonicalText(original.sections.first.html),
        quote: '序章',
        start: 0,
        end: 2,
        replacement: '修订后的序章',
      ));
      final revised = await buildKindleEdition(source, [edit]);
      expect(revised.sections.first.title, '前言');
      expect(revised.sections.last, original.sections.last);
    },
  );
}

Uint8List _withAuxiliaryRecord(List<int> payload) {
  final source = sampleKindle();
  final records = kindle.PdbFile.parse(source).records;
  final result = Uint8List(source.length + 8 + payload.length)
    ..setRange(0, 94, source)
    ..setRange(102, source.length + 8, source, 94)
    ..setRange(source.length + 8, source.length + 8 + payload.length, payload);
  ByteData.sublistView(result)
    ..setUint16(76, 3)
    ..setUint32(78, records.first.offset + 8)
    ..setUint32(86, records.last.offset + 8)
    ..setUint32(94, source.length + 8);
  return result;
}

RichWorkPatch _firstChapterPatch(Uint8List source) {
  final shown = EpubSource.canonicalText(
    readKindleBook(source).sections.first.html,
  );
  const quote = '格式';
  final start = shown.indexOf(quote);
  return RichWorkPatch.fromEdit((
    section: 0,
    displayed: shown,
    quote: quote,
    start: start,
    end: start + quote.length,
    replacement: '更长的替换文字',
  ));
}

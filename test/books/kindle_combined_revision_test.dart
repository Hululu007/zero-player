import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kindle_unpack/kindle_unpack.dart' as kindle;
import 'package:zero_player/features/books/data/epub_source.dart';
import 'package:zero_player/features/books/data/kindle_book.dart';
import 'package:zero_player/features/books/data/kindle_text.dart';
import 'package:zero_player/features/books/data/kindle_text_revision.dart';
import 'package:zero_player/features/books/data/rich_book.dart';
import 'package:zero_player/features/books/domain/rich_work_history.dart';

import '../../test_support/local_book_fixtures.dart';

const _marker = '<p id="route-marker">';
const _first = 'Café Technical introduction.';
const _second = 'Café Technical trail remains.';
const _link = 'Go to checkpoint';

void main() {
  test(
    'rewrites both encodings and directories of a combined Kindle',
    () async {
      final source = _book();
      final original = [...source];
      final before = readKindleBook(source);
      final patches = [
        _patch(before, 0, 'Technical', '中文🐾', last: true),
        _patch(before, 1, 'Second stretch', 'Trail'),
      ];
      expect(await verifyKindleEditionPatches(source, patches), 3);

      final result = await buildKindleEdition(source, patches);
      final legacy = readKindleBook(result.bytes, legacy: true);
      expect(legacy.sections, hasLength(4));
      expect(legacy.sections.first.text, contains('Classic contents'));
      expect(legacy.sections[1].text, contains(_first));
      expect(legacy.sections[1].text, contains('Café 中文🐾 trail remains.'));
      expect(legacy.sections[2].text, contains('Trail'));
      expect(result.sections[0].text, contains('Café 中文🐾 trail remains.'));
      expect(result.sections[1].text, contains('Trail'));
      expect(result.sections.last, before.sections.last);
      expect(source, original);
      _expectPreservedContainer(source, result.bytes);
    },
  );

  test(
    'rejects a divergent companion while its KF8 text remains readable',
    () async {
      final source = _book(legacyPassage: 'Different context with Technical.');
      final before = readKindleBook(source);
      final patch = _patch(before, 0, 'Technical', 'Rewritten', last: true);
      await expectLater(
        verifyKindleEditionPatches(source, [patch]),
        throwsFormatException,
      );
      await expectLater(
        buildKindleEdition(source, [patch]),
        throwsFormatException,
      );
      expect(readKindleBook(source).sections.first, before.sections.first);
    },
  );

  test(
    'rejects a malformed legacy filepos during verification and writing',
    () async {
      final source = _book(filePosition: '9999999999');
      final patch = _patch(
        readKindleBook(source),
        0,
        'Technical',
        'Updated',
        last: true,
      );
      await expectLater(
        verifyKindleEditionPatches(source, [patch]),
        throwsFormatException,
      );
      await expectLater(
        buildKindleEdition(source, [patch]),
        throwsFormatException,
      );
    },
  );

  test('checks encryption in the legacy rendition before either write', () {
    final source = _book(legacyProtected: true);
    expect(() => readKindleBook(source), throwsA(isA<KindleProtected>()));
  });
}

Uint8List _book({
  String legacyPassage = _second,
  String filePosition = mobiFixtureFilePosition,
  bool legacyProtected = false,
}) {
  final modern = sampleHuffmanKindle(
    sampleFragmentedKindle(
      [
        (
          skeleton: [
            '<h1>Route notes</h1><p>$_first</p>',
            '<p><a href="$kindleFixturePosition">$_link</a></p>',
          ],
          fragments: ['<p>$_second</p>'],
        ),
        (
          skeleton: ['<h1>Checkpoint</h1>', ''],
          fragments: ['<p>Second stretch</p>$_marker石桥 🐾</p>'],
        ),
        (skeleton: ['<h1>Map</h1>', ''], fragments: ['<p>Unchanged</p>']),
      ],
      navigation: (fragment: 1, marker: _marker),
    ),
    navigationTrailer: true,
  );
  return sampleCombinedKindle(
    modern,
    '<html><head><guide><reference type="text" filepos=$mobiFixtureFilePosition />'
    '</guide></head><body><h1>Classic contents</h1>'
    '<p><a filepos=$mobiFixtureFilePosition>Read checkpoint</a></p>'
    '<mbp:pagebreak/><h1>Route notes</h1> <div>$_first</div>'
    '<div><font face="serif">$legacyPassage</font></div>'
    '<p><a filepos="$filePosition">$_link</a></p>'
    '<mbp:pagebreak/><h1>Checkpoint</h1> <p>Second stretch</p>'
    '$_marker&#30707;&#26725; &#128062;</p>'
    '<mbp:pagebreak/><h1>Map</h1><p>Unchanged</p>'
    '<img recindex="00001" alt="" /></body></html>',
    marker: _marker,
    windows1252: true,
    legacyProtected: legacyProtected,
  );
}

RichWorkPatch _patch(
  RichBook book,
  int section,
  String quote,
  String replacement, {
  bool last = false,
}) {
  final displayed = EpubSource.canonicalText(book.sections[section].html);
  final start = last ? displayed.lastIndexOf(quote) : displayed.indexOf(quote);
  expect(start, isNonNegative);
  return RichWorkPatch.fromEdit((
    section: section,
    displayed: displayed,
    start: start,
    end: start + quote.length,
    quote: quote,
    replacement: replacement,
  ));
}

void _expectPreservedContainer(Uint8List original, Uint8List edited) {
  final input = kindle.PdbFile.parse(original);
  final output = kindle.PdbFile.parse(edited);
  final old = kindle.KindleFile.inspect(input);
  final revised = kindle.KindleFile.inspect(output);
  expect(revised.format, kindle.KindleFormat.combo);
  expect(revised.kf8!.recordOffset, old.kf8!.recordOffset);
  expect(output.records, hasLength(input.records.length));
  final boundary = revised.kf8!.recordOffset - 1;
  expect(output.records[boundary].data, ascii.encode('BOUNDARY'));
  final classic = revised.mobi7!;
  final image = classic.mobi.firstImageIndex;
  expect(image, old.mobi7!.mobi.firstImageIndex);
  expect(output.records[image].data, input.records[image].data);
  expect(output.records[image].data.take(4), [0x89, 0x50, 0x4e, 0x47]);

  final text = latin1.decode(decodeKindleText(output, classic));
  final target = text.indexOf(_marker);
  expect(text, contains('&#20013;&#25991;&#128062;'));
  expect(_startPositions(output.records.first.data), [target]);
  expect(
    _startPositions(output.records[revised.kf8!.recordOffset].data).first,
    target,
  );
  expect(kindle.IndxData.read(output, 2).entries.last.tagMap[1], [target]);
  expect(
    RegExp(r'filepos="?([0-9]+)').allMatches(text).map((m) => int.parse(m[1]!)),
    [target, target, target],
  );
}

List<int> _startPositions(Uint8List header) {
  final fields = ByteData.sublistView(header);
  final exth = 16 + fields.getUint32(20);
  var at = exth + 12;
  final offsets = <int>[];
  for (var i = 0; i < fields.getUint32(exth + 8); i++) {
    if (fields.getUint32(at) == 116) offsets.add(fields.getUint32(at + 8));
    at += fields.getUint32(at + 4);
  }
  return offsets;
}

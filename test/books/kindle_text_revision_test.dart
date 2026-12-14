import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kindle_unpack/kindle_unpack.dart' as kindle;
import 'package:zero_player/features/books/data/epub_source.dart';
import 'package:zero_player/features/books/data/kindle_book.dart';
import 'package:zero_player/features/books/data/kindle_text_revision.dart';
import 'package:zero_player/features/books/data/rich_book.dart';
import 'package:zero_player/features/books/domain/rich_document_access.dart';
import 'package:zero_player/features/books/domain/rich_work_history.dart';

import '../../test_support/local_book_fixtures.dart';

const _quote = '重复😀';
const _replacement = '选中的第二段 🐾 & <保留>';
const _body = '<h1>第一章</h1><p>$_quote &amp; $_quote</p>';

void main() {
  for (final kf8 in [false, true]) {
    test(
      'edits the exact UTF-16 occurrence in ${kf8 ? 'AZW3' : 'MOBI'}',
      () => _roundTrip(kf8),
    );
    test(
      'assembles a multi-selection ${kf8 ? 'AZW3' : 'MOBI'} version against the immutable original',
      () => _verifyKindleBranchWriter(kf8),
    );
  }
  _testResourceFlows();
  _testHuffmanSource();
  _testFragmentedAzw3();
  test(
    'Kindle history rejects stale displays, overlap and full records',
    () async {
      final source = sampleKindle(markup: '<html><body>$_body</body></html>');
      final edit = await _selection(source);
      final patch = RichWorkPatch.fromEdit(edit);
      final alternate = _patch(0, edit.displayed, _quote, '另一版', last: true);
      await expectLater(
        buildKindleEdition(source, [patch, alternate]),
        throwsFormatException,
      );
      final full = _patch(0, edit.displayed, _quote, 'a' * 4096, last: true);
      await expectLater(
        verifyKindleEditionPatches(source, [full]),
        throwsFormatException,
      );
      final wrong = _patch(
        0,
        '${edit.displayed} Changed display',
        _quote,
        '另一版',
      );
      await expectLater(
        verifyKindleEditionPatches(source, [wrong]),
        throwsFormatException,
      );
    },
  );
  test(
    'Windows-1252 stays in its original encoding across a Unicode rewrite',
    () async {
      final source = sampleKindle(
        windows1252: true,
        markup:
            '<html><body><p>Café costs \u0080. Café remains.</p></body></html>',
      );
      final original = Uint8List.fromList(source);
      final before = await readKindleBookOffThread(source);
      final displayed = EpubSource.canonicalText(before.sections.single.html);
      expect(displayed, 'Café costs €. Café remains.');
      final patch = _patch(0, displayed, 'Café', '改写🐾', last: true);
      final built = await buildKindleEdition(source, [patch]);
      final pdb = kindle.PdbFile.parse(built.bytes);
      expect(kindle.KindleFile.inspect(pdb).mobi7!.mobi.textEncoding, 1252);
      expect(
        latin1.decode(pdb.records[1].data),
        '<html><body><p>Café costs \u0080. &#25913;&#20889;&#128062; remains.</p></body></html>',
      );
      expect(built.changed.single, 'Café costs €. 改写🐾 remains.');
      expect(await verifyKindleEditionPatches(source, [patch]), 1);
      expect(source, original);
    },
  );
  test(
    'rejects edits that change a Kindle layout containing byte positions',
    () async {
      final source = sampleKindle(
        markup: '<html><body>$_body<a filepos="74">链接</a></body></html>',
      );
      final edit = await _selection(source);
      await expectLater(_write(source, edit), throwsFormatException);
    },
  );
  test('a Kindle with DRM stays protected', () async {
    final clear = sampleKindle(markup: '<html><body>$_body</body></html>');
    await expectLater(
      _write(sampleKindle(protected: true), await _selection(clear)),
      throwsA(isA<KindleProtected>()),
    );
  });
  test('rewriting an overlap trailer updates the PalmDOC flag field', () async {
    final clear = sampleKindle(markup: '<html><body>$_body</body></html>');
    final source = Uint8List(clear.length + 1)
      ..setRange(0, clear.length, clear);
    final offset = kindle.PdbFile.parse(source).records.first.offset;
    ByteData.sublistView(source).setUint16(offset + 0xf2, 1);
    final result = await _write(source, await _selection(source));
    final parsed = kindle.KindleFile.inspect(kindle.PdbFile.parse(result));
    expect(parsed.mobi7!.mobi.extraDataFlags, 0);
  });
}

void _testFragmentedAzw3() {
  test(
    'relocates both index blocks after edits in separate KF8 chapters',
    () async {
      final raw = _fragmentedKindle();
      final frozen = Uint8List.fromList(raw);
      final before = await readKindleBookOffThread(raw);
      final displays = [
        for (final section in before.sections)
          EpubSource.canonicalText(section.html),
      ];
      expect(displays, ['第一章$_quote / 前中后$_quote', '第二章路牌', '原样保留\uFFFC']);
      final expanded = '$_replacement ${'灯' * 44}';
      final patches = [
        _patch(1, displays[1], '路牌', '灯'),
        _patch(0, displays.first, _quote, expanded, last: true),
        _patch(0, displays.first, '前中后', '跨分片 🐾'),
      ];
      expect(await verifyKindleEditionPatches(raw, patches), 3);
      final edition = await buildKindleEdition(raw, patches);
      expect(edition.changed, ['第一章$_quote / 跨分片 🐾$expanded', '第二章灯']);
      expect(edition.sections[2], before.sections[2]);
      expect(raw, frozen);
      _expectRelocatedKf8(raw, edition.bytes);
    },
  );

  test(
    'keeps the chapters of a multi-skeleton file without a fragment table',
    () async {
      final raw = sampleFragmentedKindle([
        (skeleton: ['<h1>向导</h1><p>保持</p>'], fragments: []),
        (skeleton: ['<h1>记录</h1><p>旧路牌</p>'], fragments: []),
      ]);
      final book = await readKindleBookOffThread(raw);
      expect(book.sections, hasLength(2));
      final shown = EpubSource.canonicalText(book.sections[1].html);
      final patch = _patch(1, shown, '旧路牌', '新路牌 🐾');
      final edition = await buildKindleEdition(raw, [patch]);
      expect(edition.changed, ['记录新路牌 🐾\uFFFC']);
      expect(edition.sections.first, book.sections.first);
    },
  );

  test(
    'rejects a wrong physical fragment position even if the reader can splice it',
    () async {
      final raw = _fragmentedKindle();
      final (pdb, section) = _parsedKf8(raw);
      final block = pdb.records[section.mobi.fragmentIndex! + 1];
      final fields = ByteData.sublistView(block.data);
      final row = fields.getUint16(fields.getUint32(20) + 4);
      final stored = row + 2 + block.data[row] + 3;
      expect(block.data[stored], 0x80);
      raw[block.offset + stored] = 0x81;
      final original = await readKindleBookOffThread(raw);
      final display = EpubSource.canonicalText(original.sections[0].html);
      await expectLater(
        verifyKindleEditionPatches(raw, [_patch(0, display, _quote, '新文字')]),
        throwsFormatException,
      );
    },
  );
}

Uint8List _fragmentedKindle() => sampleFragmentedKindle([
  (
    skeleton: ['<h1>第一章</h1><p>$_quote / 前', '后</p><p>', '</p>'],
    fragments: ['中', _quote],
  ),
  (skeleton: ['<h1>第二章</h1><p>', '</p>'], fragments: ['路牌']),
  (skeleton: ['<p id="original-map">原样保留</p>'], fragments: []),
]);

(kindle.PdbFile, kindle.KindleSection) _parsedKf8(Uint8List bytes) {
  final pdb = kindle.PdbFile.parse(bytes);
  return (pdb, kindle.KindleFile.inspect(pdb).kf8!);
}

void _expectRelocatedKf8(Uint8List before, Uint8List after) {
  final (oldPdb, oldSection) = _parsedKf8(before);
  final (newPdb, newSection) = _parsedKf8(after);
  final oldSkeletons = kindle.SkeletonTable.parse(oldPdb, oldSection.mobi);
  final newSkeletons = kindle.SkeletonTable.parse(newPdb, newSection.mobi);
  final oldFragments = kindle.FragmentTable.parse(oldPdb, oldSection.mobi);
  final newFragments = kindle.FragmentTable.parse(newPdb, newSection.mobi);
  expect(newSkeletons.entries.map((row) => row.fragmentCount), [2, 1, 0]);
  expect(newFragments.entries.map((row) => row.fileNumber), [0, 0, 1]);
  expect(newFragments.entries[1].length, greaterThan(127));
  expect(
    newFragments.entries[1].insertPosition,
    greaterThan(oldFragments.entries[1].insertPosition),
  );
  expect(
    newSkeletons.entries[1].start,
    greaterThan(oldSkeletons.entries[1].start),
  );
  expect(newFragments.entries[2].length, utf8.encode('灯').length);
  final fdst = newSection.mobi.fdstRecord!;
  final oldFlows = kindle.FdstTable.parse(oldPdb.records[fdst].data).entries;
  final newFlows = kindle.FdstTable.parse(newPdb.records[fdst].data).entries;
  final oldText = oldPdb.records[1].data;
  final newText = newPdb.records[1].data;
  expect(
    newText.sublist(newFlows.first.end),
    oldText.sublist(oldFlows.first.end),
  );
  final image = newSection.mobi.firstImageIndex;
  expect(newPdb.records[image].data, oldPdb.records[image].data);
}

void _testHuffmanSource() {
  for (final styled in [false, true]) {
    test(
      'rewrites and reopens a HUFF/CDIC ${styled ? 'AZW3 with resources' : 'MOBI'}',
      () => _checkHuffmanRewrite(styled),
    );
  }
  test(
    'rejects a dictionary overlapping text or a damaged CDIC record',
    () async {
      final source = sampleHuffmanKindle(sampleStyledKindle(_body));
      final edit = await _selection(source);
      final records = kindle.PdbFile.parse(source).records;
      final overlapping = Uint8List.fromList(source);
      ByteData.sublistView(
        overlapping,
      ).setUint32(records.first.offset + 0x70, 1);
      final damaged = Uint8List.fromList(source)..[records.last.offset] = 0;
      for (final invalid in [overlapping, damaged]) {
        await expectLater(_write(invalid, edit), throwsFormatException);
        await expectLater(
          verifyKindleEditionPatches(invalid, [RichWorkPatch.fromEdit(edit)]),
          throwsFormatException,
        );
      }
    },
  );
}

Future<void> _checkHuffmanRewrite(bool styled) async {
  final source = sampleHuffmanKindle(
    styled ? sampleStyledKindle(_body) : sampleKindle(markup: _body),
  );
  final frozen = Uint8List.fromList(source);
  final original = kindle.PdbFile.parse(source);
  final sourceLayout = kindle.KindleFile.inspect(original);
  final input = (sourceLayout.kf8 ?? sourceLayout.mobi7)!;
  final dictionary = input.mobi.huffmanRecordOffset;
  expect(input.palmDoc.compression, kindle.CompressionType.huffCdic);
  expect(input.mobi.huffmanRecordCount, 3);
  expect(original.records[1].data.length, 1);
  final edit = await _selection(source);
  expect(
    await verifyKindleEditionPatches(source, [RichWorkPatch.fromEdit(edit)]),
    1,
  );
  final result = await _write(source, edit);
  expect(source, frozen);

  final rewritten = kindle.PdbFile.parse(result);
  final layout = kindle.KindleFile.inspect(rewritten);
  final output = (layout.kf8 ?? layout.mobi7)!;
  expect(layout.format, sourceLayout.format);
  expect(output.palmDoc.compression, kindle.CompressionType.none);
  expect(output.mobi.huffmanRecordOffset, 0);
  expect(output.mobi.huffmanRecordCount, 0);
  expect(rewritten.records.length, original.records.length);
  for (final record in rewritten.records.skip(dictionary)) {
    expect(record.data, [0, 0]);
  }
  if (styled) {
    expect(output.mobi.fdstRecord, input.mobi.fdstRecord);
    expect(output.mobi.firstImageIndex, input.mobi.firstImageIndex);
    final oldImage = original.records[input.mobi.firstImageIndex].data;
    expect(rewritten.records[output.mobi.firstImageIndex].data, oldImage);
  }
  final display = edit.displayed.replaceRange(
    edit.start,
    edit.end,
    _replacement,
  );
  final next = _patch(0, display, _replacement, '再次采用');
  expect(await verifyKindleEditionPatches(result, [next]), 1);
  final rebuilt = await buildKindleEdition(result, [next]);
  expect(rebuilt.changed.single, display.replaceFirst(_replacement, '再次采用'));
}

void _testResourceFlows() {
  for (final replacement in [_replacement, '末']) {
    test(
      'AZW3 retains CSS and PNG after a ${replacement == _replacement ? 'longer' : 'shorter'} rewrite',
      () => _checkStyledKindle(replacement),
    );
  }
  test(
    'AZW3 rejects inconsistent flow counts and overlapping ranges',
    () async {
      final source = sampleStyledKindle(_body);
      final edit = await _selection(source);
      final pdb = kindle.PdbFile.parse(source);
      final section = kindle.KindleFile.inspect(pdb).kf8!;
      final directory = pdb.records[section.mobi.fdstRecord!].offset;
      final mismatched = Uint8List.fromList(source);
      ByteData.sublistView(
        mismatched,
      ).setUint32(pdb.records.first.offset + 0xc4, 2);
      final overlapped = Uint8List.fromList(source);
      final fields = ByteData.sublistView(overlapped);
      fields.setUint32(directory + 20, fields.getUint32(directory + 16) - 1);
      for (final malformed in [mismatched, overlapped]) {
        await expectLater(_write(malformed, edit), throwsFormatException);
        await expectLater(
          verifyKindleEditionPatches(malformed, [RichWorkPatch.fromEdit(edit)]),
          throwsFormatException,
        );
      }
    },
  );
  test(
    'AZW3 rejects stylesheet references to mutable byte positions',
    () async {
      final source = sampleStyledKindle(
        _body,
        styles: ['p { background: url("kindle:pos:fid:0000:off:000000002"); }'],
      );
      await expectLater(
        _write(source, await _selection(source)),
        throwsFormatException,
      );
    },
  );
}

Future<void> _checkStyledKindle(String replacement) async {
  final source = sampleStyledKindle(_body);
  final original = Uint8List.fromList(source);
  final edit = await _selection(source);
  final patch = _patch(0, edit.displayed, _quote, replacement, last: true);
  expect(await verifyKindleEditionPatches(source, [patch]), 1);
  final edition = await buildKindleEdition(source, [patch]);
  final result = edition.bytes;
  expect(edition.changed.single, '第一章$_quote & $replacement\uFFFC');
  expect(source, original);

  final before = kindle.PdbFile.parse(source);
  final after = kindle.PdbFile.parse(result);
  final section = kindle.KindleFile.inspect(after).kf8!;
  final fdst = section.mobi.fdstRecord!;
  final oldFlows = kindle.FdstTable.parse(before.records[fdst].data).entries;
  final newFlows = kindle.FdstTable.parse(after.records[fdst].data).entries;
  expect(newFlows, hasLength(3));
  final oldText = before.records[1].data;
  final newText = after.records[1].data;
  final primaryLength = newFlows.first.length;
  final shift = primaryLength - oldFlows.first.length;
  expect(shift, replacement == _replacement ? isPositive : isNegative);
  expect(newFlows.first.start, 0);
  for (var i = 1; i < oldFlows.length; i++) {
    final oldFlow = oldFlows[i];
    final newFlow = newFlows[i];
    expect(newFlow.start, oldFlow.start + shift);
    expect(newFlow.end, oldFlow.end + shift);
    expect(
      newText.sublist(newFlow.start, newFlow.end),
      oldText.sublist(oldFlow.start, oldFlow.end),
    );
  }
  final fcis = ByteData.sublistView(after.records.last.data);
  expect(fcis.getUint32(20), newText.length);
  expect(section.palmDoc.textLength, newText.length);
  expect(
    kindle.SkeletonTable.parse(after, section.mobi).entries.single.length,
    primaryLength,
  );
  expect(
    after.records[section.mobi.firstImageIndex].data,
    before.records[section.mobi.firstImageIndex].data,
  );
  final markup = utf8.decode(newText.sublist(0, primaryLength));
  expect(markup, contains('kindle:flow:0001?mime=text/css'));
  expect(markup, contains('kindle:flow:0002?mime=text/css'));
  expect(markup, contains('kindle:embed:0001?mime=image/png'));
}

Future<void> _verifyKindleBranchWriter(bool kf8) async {
  final divider = kf8 ? '' : '<mbp:pagebreak/>';
  final markup =
      '<html><body><h1>First</h1>'
      '<p style="text-align:center">$_quote &amp; $_quote. Finish.</p>'
      '$divider<h1>Second</h1><p>Technical appendix.</p>'
      '<p id="keep">Preserve this paragraph.</p></body></html>';
  final raw = kf8 ? sampleIndexedKindle(markup) : sampleKindle(markup: markup);
  final frozen = Uint8List.fromList(raw);
  final source = await readKindleBookOffThread(raw);
  final first = EpubSource.canonicalText(source.sections.first.html);
  final section = kf8 ? 0 : 1;
  final second = EpubSource.canonicalText(source.sections[section].html);
  final a = _patch(0, first, _quote, _replacement, last: true);
  final b = _patch(0, first, 'Finish', 'Closing phrase');
  final c = _patch(section, second, 'Technical', 'Updated');
  final historical = _patch(0, first, _quote, '上一个改写', last: true);
  expect(
    await verifyKindleEditionPatches(raw, [a, b, c, historical]),
    kf8 ? 1 : 2,
  );
  final edition = await buildKindleEdition(raw, [c, a, b]);
  final decoded = kindle.PdbFile.parse(edition.bytes);
  final content = utf8.decode(decoded.records[1].data);
  expect(
    content,
    contains(
      '<p style="text-align:center">$_quote &amp; '
      '选中的第二段 🐾 &amp; &lt;保留&gt;. Closing phrase.</p>',
    ),
  );
  expect(content, contains('<p>Updated appendix.</p>'));
  expect(content, contains('<p id="keep">Preserve this paragraph.</p>'));
  expect(edition.sections.length, kf8 ? 1 : 2);
  expect(edition.changed, hasLength(kf8 ? 1 : 2));
  expect(raw, frozen);
}

RichWorkPatch _patch(
  int section,
  String displayed,
  String quote,
  String replacement, {
  bool last = false,
}) {
  final start = last ? displayed.lastIndexOf(quote) : displayed.indexOf(quote);
  expect(start, isNonNegative);
  return RichWorkPatch.fromEdit((
    section: section,
    displayed: displayed,
    quote: quote,
    start: start,
    end: start + quote.length,
    replacement: replacement,
  ));
}

Future<void> _roundTrip(bool kf8) async {
  const tail = '<h1>第二章</h1><p>保持第二章正文。</p>';
  final markup =
      '<html><body>$_body${kf8 ? tail : '<mbp:pagebreak/>$tail'}</body></html>';
  final source = kf8
      ? sampleIndexedKindle(markup)
      : sampleKindle(markup: markup);
  final original = Uint8List.fromList(source);
  final edit = await _selection(source);
  final result = await _write(source, edit);
  expect(source, original);
  final pdb = kindle.PdbFile.parse(result);
  final decoded = kindle.KindleFile.inspect(pdb);
  expect(
    decoded.format,
    kf8 ? kindle.KindleFormat.kf8Only : kindle.KindleFormat.mobi7Only,
  );
  expect(
    decoded.kf8?.palmDoc.textLength ?? decoded.mobi7?.palmDoc.textLength,
    pdb.records[1].data.length,
  );
  final raw = utf8.decode(pdb.records[1].data);
  if (kf8) {
    final indexed = kindle.SkeletonTable.parse(
      pdb,
      decoded.kf8!.mobi,
    ).entries.single;
    expect(indexed.length, pdb.records[1].data.length);
  }
  expect(raw, contains('$_quote &amp; 选中的第二段 🐾 &amp; &lt;保留&gt;'));
  expect(raw, contains(tail));
  final opened = await readKindleBookOffThread(result);
  expect(
    EpubSource.canonicalText(opened.sections.first.html),
    edit.displayed.replaceRange(edit.start, edit.end, _replacement),
  );
  expect(opened.sections.length, kf8 ? 1 : 2);
}

Future<RichTextEdit> _selection(Uint8List original) async {
  final book = await readKindleBookOffThread(original);
  final displayed = EpubSource.canonicalText(book.sections.first.html);
  final start = displayed.lastIndexOf(_quote);
  expect(start, greaterThan(displayed.indexOf(_quote)));
  return (
    section: 0,
    displayed: displayed,
    quote: _quote,
    start: start,
    end: start + _quote.length,
    replacement: _replacement,
  );
}

Future<Uint8List> _write(Uint8List bytes, RichTextEdit edit) =>
    writeKindleTextRevision(
      bytes: bytes,
      edit: edit,
      canonicalText: EpubSource.canonicalText,
    );

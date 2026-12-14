import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kindle_unpack/kindle_unpack.dart' as kindle;
import 'package:zero_player/features/books/data/epub_source.dart';
import 'package:zero_player/features/books/data/kindle_kf8_positions.dart';
import 'package:zero_player/features/books/data/kindle_text.dart';
import 'package:zero_player/features/books/data/kindle_text_revision.dart';
import 'package:zero_player/features/books/data/rich_book.dart';
import 'package:zero_player/features/books/domain/rich_work_history.dart';

import '../../test_support/local_book_fixtures.dart';

const _original = '重复🐾后沿河看标记。';
const _revised = '沿着第二条河岸走到检查点 📖。';
const _first = '第一次';
const _newFirst = '从北门出发';

void main() {
  test(
    'relocates cross-chapter links, nested NCX, the guide and EXTH',
    () async {
      final source = _book();
      final frozen = Uint8List.fromList(source);
      final before = await readKindleBookOffThread(source);
      final original = _navigation(source);
      final patches = [
        _patch(before, 0, _first, _newFirst),
        _patch(before, 1, _original, _revised),
      ];
      expect(await verifyKindleEditionPatches(source, patches), 3);
      final edition = await buildKindleEdition(source, patches);
      final revised = _navigation(edition.bytes);
      final localDelta = _utf8Delta(_original, _revised);
      final firstDelta = _utf8Delta(_first, _newFirst);
      final positionDelta = firstDelta + localDelta;

      expect(original.flags, 2);
      expect(revised.flags, 0);
      expect(revised.tags[0][6], [0, 0]);
      expect(
        revised.tags[0][2]!.single,
        original.tags[0][2]!.single + positionDelta,
      );
      expect(revised.tags[0][22], [1]);
      expect(revised.tags[0][23], [1]);
      expect(revised.tags[1][21], [0]);
      expect(
        revised.tags[1][1]!.single,
        original.tags[1][1]!.single + positionDelta,
      );
      expect(revised.tags[1][2], original.tags[1][2]);
      expect(revised.tags[1][6], [1, original.guide.offset + localDelta]);
      expect(revised.guide, revised.reference);
      expect(revised.start, original.start + positionDelta);
      expect(revised.strings, original.strings);
      expect(edition.sections[2], before.sections[2]);
      expect(
        edition.sections.first.html,
        contains('epub-section:1#route-marker'),
      );
      expect(
        EpubSource(edition.sections[1].html).destinations['route-marker'],
        greaterThan(0),
      );
      expect(source, frozen);
    },
  );

  test(
    'preserves a stable destination for an aid-only Kindle anchor',
    () async {
      final source = _book(attribute: 'aid');
      final before = await readKindleBookOffThread(source);
      final old = _resolvedHref(before.sections[2].html);
      expect(old.path, '1');
      expect(old.fragment, isNotEmpty);
      final edition = await buildKindleEdition(source, [
        _patch(before, 1, _original, _revised),
      ]);
      expect(_resolvedHref(edition.sections[2].html), old);
      expect(
        EpubSource(edition.sections[1].html).destinations[old.fragment],
        greaterThan(0),
      );
    },
  );

  test(
    'keeps reading available and refuses to export a broken position link',
    () async {
      final raw = _book(link: 'kindle:pos:fid:00VV:off:0000000000');
      final shown = await readKindleBookOffThread(raw);
      expect(shown.sections.first.html, isNot(contains('href=')));
      await expectLater(
        buildKindleEdition(raw, [_patch(shown, 0, _first, _newFirst)]),
        throwsFormatException,
      );
    },
  );
}

int _utf8Delta(String from, String to) =>
    utf8.encode(to).length - utf8.encode(from).length;

Uint8List _book({
  String attribute = 'id',
  String link = kindleFixturePosition,
}) {
  final marker = '<p $attribute="route-marker">';
  final jump = '<p><a href="$link">查看标记</a></p>';
  return sampleHuffmanKindle(
    sampleFragmentedKindle(
      [
        (skeleton: ['<h1>路线</h1>', jump], fragments: ['<p>$_first</p>']),
        (
          skeleton: ['<h1>附录</h1>', ''],
          fragments: ['<p>$_original</p>$marker石桥旁的标记</p>'],
        ),
        (skeleton: ['<h1>返回</h1>', jump], fragments: ['<p>保留原样</p>']),
      ],
      navigation: (fragment: 1, marker: marker),
    ),
    navigationTrailer: true,
  );
}

RichWorkPatch _patch(
  RichBook book,
  int index,
  String quote,
  String replacement,
) {
  final displayed = EpubSource.canonicalText(book.sections[index].html);
  final start = displayed.indexOf(quote);
  expect(start, greaterThanOrEqualTo(0));
  return RichWorkPatch.fromEdit((
    section: index,
    displayed: displayed,
    quote: quote,
    start: start,
    end: start + quote.length,
    replacement: replacement,
  ));
}

Uri _resolvedHref(String html) =>
    Uri.parse(RegExp(r'href="(epub-section:[^"]+)"').firstMatch(html)![1]!);

({
  int flags,
  int start,
  List<Map<int, List<int>>> tags,
  Kf8Position guide,
  Kf8Position reference,
  List<String> strings,
})
_navigation(Uint8List bytes) {
  final file = kindle.PdbFile.parse(bytes);
  final section = kindle.KindleFile.inspect(file).kf8!;
  final header = file.records.first.data;
  final guide = kindle.IndxData.read(
    file,
    kindleHeaderIndex(header, kf8GuideField)!,
  ).entries.single.tagMap[6]!;
  final ncx = kindle.IndxData.read(
    file,
    kindleHeaderIndex(header, kindleNcxField)!,
  );
  final text = latin1.decode(decodeKindleText(file, section));
  final href = RegExp(r'href="(kindle:pos:[^"]+)"').firstMatch(text)![1]!;
  return (
    flags: section.mobi.extraDataFlags,
    start: ByteData.sublistView(
      header,
    ).getUint32(16 + section.mobi.headerLength + 20),
    tags: [for (final row in ncx.entries) row.tagMap],
    guide: (fragment: guide[0], offset: guide[1]),
    reference: parseKf8Position(href)!,
    strings: [for (final label in ncx.ctoc.values) utf8.decode(label)],
  );
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_fonts.dart';
import 'package:zero_player/features/books/data/legado/legado_ttf.dart';
import 'package:zero_player/features/books/domain/book.dart';

import '../../test_support/legado_font_fixture.dart';

void main() {
  test(
    'glyph matching supports supplementary planes, short and long locations and repeated flags',
    () {
      final wrong = LegadoTtf(testLegadoFont(0x20001));
      final right = LegadoTtf(testLegadoFont(0x4e09, longOffset: true));
      expect(wrong.glyphId(0x20001), 1);
      expect(wrong.shape(0x20001), '8,0|12,0');
      expect(right.unicode(wrong.shape(0x20001)), 0x4e09);
      expect(wrong.replace('开\u{20001} \t陌', right, false), '开三 \t陌');
      expect(wrong.replace('开\u{20001} \t陌', right, true), '三 \t');
      expect(wrong.shape(0), isNull);
      expect(wrong.byId(2), isNull);
      expect(wrong.unicode(null), 0);
    },
  );
  test(
    'malformed or oversized fonts have no mapping, approved inline inputs stay local',
    () {
      final data = testLegadoFont(0xe123);
      final fonts = LegadoFonts();
      Object? open(Object value) =>
          fonts.invoke('open', [value, true], const {});
      expect(open('not a font'), isNull);
      expect(open([1, 2, 3]), isNull);
      expect(open(base64.encode(data)), 0);
      expect(open(base64.encode(data)), 0);
      expect(open(data.map((v) => v.toSigned(8)).toList()), 1);
      expect(fonts.invoke('shape', [1, 0xe123], const {}), '8,0|12,0');
      expect(
        () => LegadoTtf(Uint8List(LegadoTtf.byteLimit + 1)),
        throwsFormatException,
      );
      for (final pos in [0, 20, 142, 152, 160, 196, 204, 212, 220]) {
        final invalid = Uint8List.fromList(data);
        invalid[pos] = 255;
        expect(
          () => LegadoTtf(invalid),
          throwsFormatException,
          reason: 'offset $pos',
        );
      }
    },
  );
  test('font mappings need review even with no other remote helpers', () {
    final source = parseBookSourceRecord({
      'bookSourceName': '字形',
      'bookSourceUrl': 'https://font.fixture.example',
      'searchUrl': '/search?key={{key}}',
      'ruleContent': {
        'content': 'p@text',
        'replaceRegex': '@js:java.queryTTF(src);result',
      },
    });
    expect(source.needsScriptReview, isTrue);
    expect(source.legado!.cautions.join(), contains('TrueType'));
    expect(
      bookScriptApprovalKey(BookSource.fromJson(source.toJson())),
      startsWith('font-map-v1:'),
    );
  });
}

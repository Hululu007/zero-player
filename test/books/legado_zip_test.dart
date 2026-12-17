import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:enough_convert/gbk.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';
import 'package:zero_player/features/books/data/legado/legado_zip.dart';
import 'package:zero_player/features/books/domain/book.dart';

void main() {
  List<int> pack(Map<String, List<int>> files) {
    final archive = Archive();
    for (final file in files.entries) {
      archive.addFile(ArchiveFile.bytes(file.key, file.value));
    }
    return ZipEncoder().encode(archive);
  }

  final data = pack({
    'intro': utf8.encode('简介'),
    'index/目录.txt': gbk.encode('第二章'),
    'empty': [],
    'raw': [255, 128, 127],
  });
  final hex = legadoZipHex(data);
  test(
    'ZIP helper preserves exact paths, charset, Java signed bytes and missing values',
    () {
      final zip = LegadoZip();
      expect(zip.read(hex, ['intro', '', false]), '简介');
      expect(zip.read(hex, ['index/目录.txt', 'GBK', false]), '第二章');
      expect(zip.read(hex.toUpperCase(), ['raw', '', true]), [-1, -128, 127]);
      expect(zip.read(hex, ['empty', '', false]), '');
      expect(zip.read(hex, ['INTRO', '', false]), '');
      expect(zip.read(hex, ['missing', '', true]), isNull);
      expect(
        () => zip.read(hex, ['intro', 'unknown', false]),
        throwsFormatException,
      );
    },
  );
  test(
    'ZIP helper rejects invalid names, inconsistent headers and oversized output',
    () {
      final zip = LegadoZip();
      for (final path in [
        '',
        '..',
        '../intro',
        'dir/../x',
        '/x',
        'C:/x',
        r'dir\file',
        'x\u0000y',
        'dir//x',
      ]) {
        expect(() => zip.read(hex, [path, '', false]), throwsFormatException);
      }
      final corrupt = List<int>.of(data);
      corrupt[14] ^= 1;
      for (final value in [
        '00',
        '504b0304',
        '504b0304XX',
        legadoZipHex(corrupt),
        legadoZipHex(
          pack({
            '../hidden': [1],
            'intro': [2],
          }),
        ),
        legadoZipHex(pack({'intro': List.filled(2 * 1024 * 1024 + 1, 0)})),
      ]) {
        expect(
          () => zip.read(value, ['intro', '', false]),
          throwsFormatException,
        );
      }
      expect(
        () => legadoZipHex(List.filled(legadoZipLimit + 1, 0)),
        throwsFormatException,
      );
      expect(
        () => zip.read(legadoZipHex(pack({'raw': List.filled(65536, 1)})), [
          'raw',
          '',
          true,
        ]),
        throwsFormatException,
      );
      final reader = LegadoZip();
      for (var i = 0; i < 32; i++) {
        reader.read(hex, ['intro', '', false]);
      }
      expect(
        () => reader.read(hex, ['intro', '', false]),
        throwsFormatException,
      );
    },
  );
  test(
    'ZIP request options persist only for declared, separately reviewed helpers',
    () {
      BookSource sample(String init) => parseBookSourceRecord({
        'bookSourceUrl': 'https://zip.fixture.example',
        'bookSourceName': '压缩书源',
        'searchUrl': '/find?key={{key}}',
        'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
        'ruleBookInfo': {'init': init, 'name': 'name'},
        'ruleContent': {'content': 'p@text'},
      });
      final ordinary = sample('article');
      final source = sample(
        '@js:JSON.parse(java.getZipStringContent(result,"info.json"))',
      );
      const target = "/a.zip,{'type':'zip','User-Agent':'value'}";
      expect(ordinary.needsScriptReview, isFalse);
      expect(
        LegadoRequest.parse(ordinary, ordinary.endpoint, target).zip,
        isFalse,
      );
      expect(source.needsScriptReview, isTrue);
      expect(bookScriptApprovalKey(source), startsWith('zip-index-v1:'));
      expect(
        bookScriptApprovalKey(BookSource.fromJson(source.toJson())),
        bookScriptApprovalKey(source),
      );
      final req = LegadoRequest.parse(source, source.endpoint, target);
      expect(req.zip, isTrue);
      expect(req.reference, 'https://zip.fixture.example/a.zip,{"type":"zip"}');
      expect(
        LegadoRequest.parse(source, source.endpoint, req.reference).zip,
        isTrue,
      );
      expect(
        () => LegadoRequest.parse(
          source,
          source.endpoint,
          'https://unconfirmed.example$target',
        ),
        throwsFormatException,
      );
    },
  );
}

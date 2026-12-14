import 'dart:convert';

import 'package:zero_player/features/books/data/book_version_prototype.dart';
import 'package:zero_player/features/books/domain/book.dart';

/// Synthetic text only. UTF-8 size varies deterministically from 2 to 5 KiB.
final class BookVersionFixture {
  static const chapterCount = 10000;
  static const baseId = 'synthetic-10000-v1';

  final book = Book(
    'local',
    BookKind.text,
    'P0 万章合成实验',
    '本机夹具',
    Uri(scheme: 'book', path: 'synthetic-version-workload-v1'),
    documentFormat: 'txt',
  );

  BookChapter chapter(int index) =>
      BookChapter('第${index + 1}章', book.uri.replace(fragment: '$index'));

  List<String> paragraphs(int index) {
    final targetBytes = 2048 + index % 3073;
    final prefixes = [for (var p = 0; p < 3; p++) '合成章 $index 段$p。\n'];
    final remaining =
        targetBytes -
        prefixes.fold<int>(
          0,
          (sum, prefix) => sum + utf8.encode(prefix).length,
        );
    // ASCII padding makes the byte budget exact, independent of UTF-16 length.
    final lengths = [remaining ~/ 3, remaining ~/ 3];
    lengths.add(remaining - lengths[0] - lengths[1]);
    return [
      for (var p = 0; p < lengths.length; p++)
        '${prefixes[p]}'
            '${String.fromCharCode(65 + (index + p) % 26) * lengths[p]}',
    ];
  }

  Iterable<VersionSourceChapter> get sources sync* {
    for (var i = 0; i < chapterCount; i++) {
      yield VersionSourceChapter(chapter(i), paragraphs(i));
    }
  }

  Map<String, Object> sizeSummary() {
    var total = 0;
    var minimum = 1 << 30;
    var maximum = 0;
    for (var i = 0; i < chapterCount; i++) {
      final bytes = paragraphs(
        i,
      ).fold<int>(0, (sum, paragraph) => sum + utf8.encode(paragraph).length);
      total += bytes;
      if (bytes < minimum) minimum = bytes;
      if (bytes > maximum) maximum = bytes;
    }
    return {
      'chapterCount': chapterCount,
      'paragraphsPerChapter': 3,
      'minChapterUtf8Bytes': minimum,
      'maxChapterUtf8Bytes': maximum,
      'totalInputUtf8Bytes': total,
    };
  }
}

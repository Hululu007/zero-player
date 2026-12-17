import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/legado/legado_content_batch.dart';
import 'package:zero_player/features/books/domain/book.dart';

void main() {
  final base = Uri.parse('https://catalogue.fixture.example/books/1/');
  final uri = base.resolve('read');
  final first = BookChapter(
    '第一章',
    uri,
    request: '$uri,{"body":{"id":1}}',
    index: 12,
  );
  final second = BookChapter(
    '第二章',
    uri,
    request: '$uri,{"body":{"id":2}}',
    index: 13,
  );
  test(
    'batch paragraphs follow the chapter formatter without replacing earlier good rows',
    () {
      final batch = LegadoContentBatch(base, [first, second]);
      expect(batch.save('row:0', r'甲&nbsp;乙\r\n丙&thinsp;丁'), isTrue);
      expect(batch.save('row:1', '<dl><dd>一</dd><dd>二</dd></dl>'), isTrue);
      expect(batch.save('row:0', '行行行行行行行行行\n' * 50000), isFalse);
      expect(batch.saved, {first.id: '甲 乙\n\n丙丁', second.id: '一\n\n二'});
    },
  );
  test(
    'batch matching is independent of write order and never uses a numeric index as a URL',
    () {
      final batch = LegadoContentBatch(base, [first, second]);
      expect(batch.save('url:read', '不明确'), isFalse);
      expect(batch.save('row:1', '<p>第二章</p>'), isTrue);
      expect(batch.save('url:$uri', '仍不明确'), isFalse);
      expect(batch.save('url:${first.request}', '第一章'), isTrue);
      expect(batch.save('url:13', '错误'), isFalse);
      expect(batch.save('row:13', '错误'), isFalse);
      expect(batch.save('row:-1', '错误'), isFalse);
      expect(batch.save('url://other.example/read', '错误'), isFalse);
      expect(batch.save('row:1', '   '), isFalse);
      expect(batch.saved, {second.id: '第二章', first.id: '第一章'});
    },
  );
  test(
    'normalized URLs must identify a selected member and oversized writes leave valid results untouched',
    () {
      final batch = LegadoContentBatch(base, [second]);
      expect(batch.save('url:./read', '原文'), isTrue);
      expect(batch.save('url:./read?other=1', '错误'), isFalse);
      expect(batch.save('row:0', '字' * 500001), isFalse);
      expect(batch.saved, {second.id: '原文'});
      expect(
        () => LegadoContentBatch(base, [first, first]),
        throwsFormatException,
      );
      expect(() => LegadoContentBatch(base, []), throwsFormatException);
      expect(
        () => LegadoContentBatch(
          base,
          List.generate(17, (i) => BookChapter('章$i', base.resolve('part/$i'))),
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'batch scripts accept raw JS and consecutive script wrappers, but reject mixed selectors',
    () {
      expect(legadoBatchScript('const marker="<js>";'), contains('"<js>"'));
      expect(legadoBatchScript('@js:call()'), startsWith('call()'));
      expect(
        legadoBatchScript('<js>first()</js> <js>second()</js>'),
        contains('second()'),
      );
      expect(
        () => legadoBatchScript('<js>noop()</js>p@text'),
        throwsFormatException,
      );
      expect(() => legadoBatchScript('<js>noop()'), throwsFormatException);
    },
  );
}

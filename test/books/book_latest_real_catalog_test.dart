import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/book_download_coordinator.dart';
import 'package:zero_player/features/books/data/book_latest_aggregation.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_chapter_alignment.dart';
import 'package:zero_player/features/books/domain/book_download_plan.dart';

import '../../test_support/book_editions_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'fallback requires a unique title on both sides and the original chapter',
    _exactFallback,
  );
  test(
    'fallback skips both ambiguous originals and downloads the unique neighbor',
    _downloadUniqueChapter,
  );
  test(
    'fallback rejects shifted titles with ambiguous or missing anchors',
    _ambiguousFallback,
  );

  test(
    'observed Ye Wujiang 68 chapter catalogue extends beyond 949 entries',
    () {
      final data =
          jsonDecode(
                File(
                  'test/fixtures/books/yewujiang_catalogs.json',
                ).readAsStringSync(),
              )
              as Map;
      List<BookChapter> catalog(String key) => [
        for (final (index, title) in (data[key]['titles'] as List).indexed)
          BookChapter(title as String, Uri.https('$key.example', '/$index')),
      ];
      final current = catalog('target'), newer = catalog('origin');
      final target = Book(
        'target',
        BookKind.text,
        '夜无疆',
        '辰东',
        Uri.https('target.example', '/book'),
      );
      final origin = Book(
        'origin',
        BookKind.text,
        '夜无疆',
        '辰东',
        Uri.https('origin.example', '/book'),
      );
      expect(current, hasLength(68));
      expect(current.last.title, '第68章');
      expect(newer.where((c) => c.title == '第68章 重回白昼世界'), hasLength(1));
      final additions = planBookLatestChapters(target, current, [
        (book: origin, chapters: newer),
      ]);
      expect(current.length + additions.length, greaterThanOrEqualTo(949));
      expect(additions.first.chapter.title, '第69章 无比期待');
      expect(additions.last.chapter, same(newer.last));
      expect(
        additions.map((c) => c.target.id).toSet(),
        hasLength(additions.length),
      );
    },
  );

  test(
    'number-only boundary requires two named consecutive anchors and no ambiguity',
    () {
      List<BookChapter> c(List<String> titles) => [
        for (final (i, title) in titles.indexed)
          BookChapter(title, Uri.https('test.example', '/$i')),
      ];
      final current = c(['第66章 从此只为自己活', '第67章 掌上明猪', '第68章']);
      final valid = c([
        '第66章 从此只为自己活',
        '第67章 掌上明猪',
        '第68章 重回白昼世界',
        '第69章 无比期待',
      ]);
      expect(bookChapterTailBoundary(current, valid), 2);
      expect(bookChapterTailBoundary(current.sublist(1), valid), isNull);
      expect(bookChapterTailBoundary(current, [...valid, ...valid]), isNull);
      expect(
        bookChapterTailBoundary([_part(9, '第68章 上卷'), ...current], valid),
        isNull,
      );
      expect(
        bookChapterTailBoundary(
          current,
          c(['第66章 其他', '第67章 掌上明猪', '第68章 重回白昼世界']),
        ),
        isNull,
      );
      expect(
        bookChapterTailBoundary(
          c(['第66章 从此只为自己活', '第67章 掌上明猪', '第68章 别的内容']),
          valid,
        ),
        isNull,
      );
      expect(
        bookChapterTailBoundary(
          current,
          c(['第66章 从此只为自己活', '第67章 掌上明猪', '第68章 重回白昼世界【上】', '第68章 重回白昼世界【下】']),
        ),
        isNull,
      );
    },
  );

  test('ambiguous or blank source boundaries cannot extend a catalog', () {
    final first = _part(1, '开篇');
    final end = _part(2, '尾声');
    final next = _part(3, '番外');
    final other = [first, end, next];
    expect(bookChapterTailBoundary([first, end], other), 1);
    expect(
      bookChapterTailBoundary([_part(0, '【尾声】'), first, end], other),
      isNull,
    );
    final blank = _part(0, '………');
    expect(bookChapterTailBoundary([blank], [blank, next]), isNull);
    expect(bookChapterTailBoundary([blank, end], [blank, end, next]), isNull);
  });
}

BookChapter _part(int index, String title) =>
    BookChapter(title, Uri.https('test.example', '/$index'));

void _exactFallback() {
  final original = _part(1, '题记');
  final repeated = _part(2, '【题 记】');
  final candidate = _part(5, '题记');
  final single = BookChapterFallbackIndex([original]);
  final ambiguous = BookChapterFallbackIndex([original, repeated]);
  final other = BookChapterFallbackIndex([candidate]);
  expect(ambiguous.match(original, other), isNull);
  expect(ambiguous.match(repeated, other), isNull);
  expect(other.match(candidate, ambiguous), isNull);
  expect(single.match(repeated, other), isNull);
  expect(single.match(_part(1, '题记'), other), same(candidate));
}

Future<void> _downloadUniqueChapter() async {
  final fixture = await BookEditionsFixture.create();
  addTearDown(fixture.close);
  final books = fixture.services.books;
  final target = fixture.book;
  final alternate = Book(
    fixture.sources['fast']!.id,
    BookKind.text,
    target.title,
    target.author,
    Uri.https('fast.example', '/book'),
  );
  final catalog = [
    BookChapter('题记', target.uri.resolve('/chapter/1')),
    BookChapter('【题记】', target.uri.resolve('/chapter/2')),
    BookChapter('出发', target.uri.resolve('/chapter/3')),
  ];
  final candidates = [
    BookChapter('题记', alternate.uri.resolve('/chapter/5')),
    BookChapter('出发', alternate.uri.resolve('/chapter/6')),
  ];
  final manager = BookDownloadCoordinator(
    books,
    loadLatestEditions: (_, _) async => [
      (book: alternate, chapters: candidates),
    ],
  );
  addTearDown(manager.close);
  final task = manager.start(
    target,
    catalog,
    const BookDownloadPlan(1, 3, true, fullBook: true, aggregateLatest: true),
    keepPlan: false,
    otherSourcesOnly: true,
  );
  await task.done.timeout(const Duration(seconds: 8));
  expect(task.status, BookDownloadStatus.partial, reason: task.error);
  expect(task.failedChapters.keys.toSet(), {catalog[0].id, catalog[1].id});
  expect(await books.store.savedText(target), {catalog.last.id});
  expect(
    fixture.http.requests.where((uri) => uri.path.startsWith('/chapter/')),
    [candidates.last.uri],
  );
}

void _ambiguousFallback() {
  final current = [_part(1, '第1章 前文'), _part(2, '第2章 对应'), _part(3, '第3章 后文')];
  final index = BookChapterFallbackIndex(current);
  final valid = [_part(4, '第4章 前文'), _part(5, '第5章 对应'), _part(6, '第6章 后文')];
  final unrelated = [valid[0], valid[1], _part(6, '第6章 异文')];
  expect(
    index.match(current[1], BookChapterFallbackIndex(valid)),
    same(valid[1]),
  );
  expect(index.match(current[1], BookChapterFallbackIndex(unrelated)), isNull);
  expect(
    index.match(_part(99, current[1].title), BookChapterFallbackIndex(valid)),
    isNull,
  );
  for (final duplicate in ['【第5章】对应', '【第4章】前文']) {
    expect(
      index.match(
        current[1],
        BookChapterFallbackIndex([...valid, _part(7, duplicate)]),
      ),
      isNull,
    );
  }
  expect(
    index.match(
      current[1],
      BookChapterFallbackIndex([...valid, _part(9, '第9章 对应')]),
    ),
    isNull,
  );
}

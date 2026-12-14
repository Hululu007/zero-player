part of 'phase_two_local_excerpt_test.dart';

const _navigationRepeat = '船队在灯塔下再次会合🙂。';
const _navigationTarget = 9;
String get _navigationBody =>
    '  序章  \r\n  \r\n${[_navigationRepeat, for (var index = 0; index < 6; index++) '港口 $index。 ${'岸边信号照亮远方的航道。' * 100}', _navigationRepeat, '终章的引航员。 ${'后来舢板沿着海湾返航。' * 200}'].join('\n\n')}';

Future<void> _checkTranslationNavigation(
  WidgetTester tester,
) => _withOfflineReader(tester, _navigationBody, (services) async {
  final store = services.books.store;
  final book = (await store.shelf()).single.book;
  final shown = tester.widget<ReaderViewport>(find.byType(ReaderViewport)).text;
  final target = shown.lastIndexOf(_navigationRepeat);
  expect(target, greaterThan(shown.indexOf(_navigationRepeat) + 4000));
  await _until(tester, () => _navigationPage(tester) == 0);
  await _openSettingsTranslationTool(tester, '已采用译文');
  await _jumpNativeTranslation(tester, 1, _navigationTarget);
  final translated = find.widgetWithText(
    SelectableText,
    'Aligned paragraph $_navigationTarget',
  );
  final source = find.widgetWithText(SelectableText, _navigationRepeat);
  await _until(tester, () => translated.hitTestable().evaluate().length == 1);
  expect(
    tester.getTopLeft(source.hitTestable()).dx,
    greaterThan(tester.getTopLeft(translated).dx),
  );

  await _tap(tester, find.text('仅译文'));
  await _until(
    tester,
    () => find.text('第 $_navigationTarget 段').evaluate().length == 1,
  );
  expect(source.hitTestable(), findsNothing);
  await _tap(tester, find.byTooltip('保存本段书签'));
  await _until(tester, () => find.text('已保存本段书签').evaluate().length == 1);
  final mark = (await ReadingMarksStore(store, book, () => true).load()).single;
  expect(mark.bookmark, isTrue);
  expect(mark.quote, _navigationRepeat);
  expect(mark.range, (start: target, end: target + _navigationRepeat.length));
  expect(_navigationPage(tester), 0);

  await _jumpNativeTranslation(tester, _navigationTarget, 2);
  await _tap(tester, find.text('第 2 段'));
  await _tap(tester, find.widgetWithText(ListTile, _navigationRepeat));
  await _until(tester, () => translated.hitTestable().evaluate().length == 1);
  await _tap(tester, find.text('返回原文'));
  await _until(tester, () => (_navigationPage(tester) ?? 0) > 1);
}, setup: _seedNativeNavigationTranslation);

double? _navigationPage(WidgetTester tester) {
  final views = find
      .descendant(
        of: find.byType(ReaderViewport),
        matching: find.byType(PageView),
      )
      .evaluate();
  if (views.length != 1) return null;
  final view = views.single.widget as PageView;
  final pager = view.controller;
  return pager?.hasClients == true ? pager!.page : null;
}

Future<void> _jumpNativeTranslation(
  WidgetTester tester,
  int from,
  int to,
) async {
  await _tap(tester, find.text('第 $from 段'));
  final input = find.byType(TextField).hitTestable();
  await _until(tester, () => input.evaluate().length == 1);
  await tester.enterText(input, '$to');
  await _tap(tester, find.text('前往段落'));
  await _until(tester, () => find.text('第 $to 段').evaluate().length == 1);
}

Future<void> _seedNativeNavigationTranslation(AppServices services) async {
  final books = services.books;
  final entry = (await books.store.shelf()).single;
  final chapter = entry.chapters.single;
  final snapshot = await BookReadingSnapshotReader(
    books,
  ).readLocal(entry.book, chapter, CancellationToken());
  final blocks = snapshot.chapter
      .blocks(BookReadingAssistant.chapterBlockLength)
      .toList();
  expect(blocks[_navigationTarget - 1].quote, _navigationRepeat);
  await BookAdoptedTranslations(books).adopt(
    book: entry.book,
    chapter: chapter,
    snapshot: snapshot,
    language: '英语',
    translated: [
      for (final (index, anchor) in blocks.indexed)
        (
          original: anchor,
          translated: 'Aligned paragraph ${index + 1}',
          index: index,
          total: blocks.length,
        ),
    ],
    check: () {},
  );
}

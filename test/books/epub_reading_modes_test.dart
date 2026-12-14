import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/reading_marks_store.dart';
import 'package:zero_player/features/books/domain/reading_mark.dart';
import 'package:zero_player/features/books/presentation/epub_html_viewport.dart';
import 'package:zero_player/features/books/presentation/reader_curl.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/books/presentation/reading_mark_span.dart';
import 'package:zero_player/features/books/presentation/rich_reader_page.dart';
import 'package:zero_player/features/books/presentation/vertical_book_text.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/rich_document_access.dart';
import 'package:zero_player/features/publications/data/publication_documents.dart';

import '../../test_support/local_book_fixtures.dart';

void main() {
  _excerptRestores();
  _searchesRenderedText();

  testWidgets(
    'EPUB retains its source position across modes, type and reopen',
    (tester) async {
      tester.view.physicalSize = const Size(440, 660);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = (await tester.runAsync(() async {
        final root = await Directory.systemTemp.createTemp(
          'epub-reading-modes-',
        );
        final services = AppServices.scoped(root, AppDatabase.memory());
        await services.settings.load();
        await services.supervision.load();
        final file = await File(
          '${root.path}/modes.epub',
        ).writeAsBytes(_modeFixture());
        final book = await services.books.importLocal(file);
        final store = services.books.store;
        await store.write(
          'books_reader_preferences',
          const ReaderPreferences(immersive: false).toJson(),
        );
        final key = 'rich_position_${book.id}';
        await store.write(key, {'index': 0, 'horizontal': true, 'offset': 0.0});
        addTearDown(() async {
          await services.close();
          await root.delete(recursive: true);
        });
        return (
          key: key,
          store: store,
          digest: book.uri.path,
          marks: ReadingMarksStore(store, book, () => true),
          reader: MaterialApp(
            home: RichReaderPage(
              repository: services.books,
              book: book,
              file: services.books.documentFile(book, 'epub'),
            ),
          ),
        );
      }))!;

      final viewport = find.byType(EpubHtmlViewport);
      await _open(tester, fixture.reader, viewport);
      final scroll = find
          .descendant(of: viewport, matching: find.byType(Scrollable))
          .first;
      double pixels() => tester.state<ScrollableState>(scroll).position.pixels;
      final start = pixels();
      expect(
        tester.state<ScrollableState>(scroll).position.maxScrollExtent,
        greaterThan(900),
      );
      await tester.dragFrom(const Offset(377, 270), const Offset(-220, 0));
      await _settle(tester);
      expect(pixels(), greaterThan(start));

      await tester.tapAt(const Offset(225, 240));
      await _settle(tester);
      expect(find.byTooltip('章节目录'), findsOneWidget);
      await tester.tap(find.byTooltip('章节目录'));
      await _settle(tester);
      expect(find.widgetWithText(ListTile, '第一章'), findsOneWidget);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await _settle(tester);
      await tester.tap(find.byTooltip('收起阅读菜单'));
      await _settle(tester);
      expect(find.byTooltip('章节目录'), findsNothing);

      await _changeMode(tester, '仿真翻页');
      expect(find.byType(ReaderCurl), findsOneWidget);
      final beforeCurl = pixels();
      await tester.dragFrom(const Offset(380, 290), const Offset(-225, 0));
      await _settle(tester);
      expect(pixels(), greaterThan(beforeCurl));

      await _changeMode(tester, '纵向分页');
      final beforeVerticalPage = pixels();
      await tester.dragFrom(const Offset(220, 420), const Offset(0, -210));
      await _settle(tester);
      expect(pixels(), greaterThan(beforeVerticalPage));

      await _changeMode(tester, '连续滚动');
      final beforeScroll = pixels();
      await tester.dragFrom(const Offset(220, 420), const Offset(0, -155));
      await _settle(tester);
      expect(pixels(), greaterThan(beforeScroll));
      Future<int> storedOffset() async {
        await tester.pump(const Duration(seconds: 4));
        return (await tester.runAsync(() async {
          final position = (await fixture.store.read(fixture.key)) as Map;
          return position['sourceOffset'] as int;
        }))!;
      }

      final source = await storedOffset();
      expect(source, greaterThan(0));
      final canonical = tester.widget<EpubHtmlViewport>(viewport).source.text;
      final paragraph = RegExp(
        r'段落 \d+',
      ).allMatches(canonical.substring(0, source + 8)).last.group(0)!;
      final markedStart = canonical.indexOf(paragraph);
      await tester.runAsync(
        () => fixture.marks.save(
          ReadingMark(
            digest: fixture.digest,
            section: 0,
            range: (start: markedStart, end: markedStart + paragraph.length),
            quote: paragraph,
            style: ReadingMarkStyle.highlight,
            bookmark: true,
          ),
        ),
      );
      void expectOriginalParagraph() {
        final original = find.textContaining('$paragraph ', findRichText: true);
        expect(original, findsOneWidget);
        expect(tester.getBottomLeft(original).dy, greaterThan(0));
        expect(tester.getTopLeft(original).dy, lessThan(610));
      }

      await tester.tap(find.byTooltip('阅读菜单'));
      await _settle(tester);
      await tester.tap(find.byTooltip('阅读样式'));
      await _settle(tester);
      await tester.tap(find.byTooltip('增大字号'));
      await _settle(tester);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await _settle(tester);
      expect(await storedOffset(), source);
      expectOriginalParagraph();

      await _tapCompactReaderAction(tester, '切换横排／竖排');
      final columns = find.byType(VerticalBookText);
      expect(columns, findsOneWidget);
      expect(await storedOffset(), source);
      await tester.pumpWidget(const SizedBox.shrink());
      await _settle(tester);

      await _open(tester, fixture.reader, columns);
      expect(await storedOffset(), source);
      await tester.tap(find.byTooltip('阅读菜单'));
      await _settle(tester);
      await _tapCompactReaderAction(tester, '切换横排／竖排');
      expect(pixels(), greaterThan(0));
      expect(await storedOffset(), source);
      expectOriginalParagraph();

      await tester.tap(find.byTooltip('阅读菜单'));
      await _settle(tester);
      await _tapCompactReaderAction(tester, '标注与关联书签');
      await tester.tap(find.text(paragraph));
      await _settle(tester);
      expect(await storedOffset(), markedStart);
      expectOriginalParagraph();

      final position = tester.state<ScrollableState>(scroll).position;
      position.jumpTo(position.maxScrollExtent);
      await _settle(tester);
      await tester.dragFrom(const Offset(220, 432), const Offset(0, -210));
      await _settle(tester);
      expect(find.text('第二章', findRichText: true), findsOneWidget);
      await tester.dragFrom(const Offset(220, 246), const Offset(0, 210));
      await _settle(tester);
      expect(
        pixels(),
        closeTo(
          tester.state<ScrollableState>(scroll).position.maxScrollExtent,
          1,
        ),
      );
      tester.view.physicalSize = const Size(320, 640);
      await _settle(tester);
      await tester.tap(find.byTooltip('阅读菜单'));
      await _settle(tester);
      final mountedViewport = tester.state<EpubHtmlViewportState>(viewport);
      final beforeSeek = pixels();
      await tester.tap(find.byType(Slider));
      await _settle(tester);
      expect(
        tester.state<EpubHtmlViewportState>(viewport),
        same(mountedViewport),
      );
      expect(pixels(), lessThan(beforeSeek));
      await tester.enterText(find.byType(TextField), '段落 89');
      await tester.pump(const Duration(milliseconds: 220));
      await _settle(tester);
      await tester.tap(find.widgetWithText(ListTile, '第一章'));
      await _settle(tester);
      final hit = tester.widget<EpubHtmlViewport>(viewport);
      expect(hit.highlight, (
        start: canonical.indexOf('段落 89'),
        end: canonical.indexOf('段落 89') + 5,
      ));
      expect(pixels(), greaterThan(start));
      expect(find.text('1 / 1 项'), findsOneWidget);
      for (final tooltip in [
        '上一个结果',
        '下一个结果',
        '退出检索导航',
        '阅读菜单',
        '上一页',
        '下一页',
      ]) {
        expect(
          tester.getRect(find.byTooltip(tooltip)).right,
          lessThanOrEqualTo(320),
        );
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}

Future<void> _tapCompactReaderAction(WidgetTester tester, String action) async {
  await tester.tap(find.byTooltip('更多阅读操作'));
  await _settle(tester);
  await tester.tap(find.text(action));
  await _settle(tester);
}

void _searchesRenderedText() {
  testWidgets('EPUB search highlights text across a break and ruby base text', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(() => _excerptFixture(false)))!;
    addTearDown(() async {
      await fixture.services.close();
      await fixture.services.root.delete(recursive: true);
    });
    final viewport = find.byType(EpubHtmlViewport);
    await _open(
      tester,
      MaterialApp(
        home: RichReaderPage(
          repository: fixture.services.books,
          book: fixture.book,
          file: fixture.file,
        ),
      ),
      viewport,
    );
    for (final (query, glyphs) in [
      ('alpha beta', ['alpha', 'beta']),
      ('東京', ['東', '京']),
    ]) {
      await tester.tap(find.byTooltip('阅读菜单'));
      await _settle(tester);
      await tester.enterText(find.widgetWithText(TextField, '全文搜索'), query);
      await tester.pump(const Duration(milliseconds: 220));
      await _settle(tester);
      await tester.tap(find.widgetWithText(ListTile, '第一章'));
      await _settle(tester);
      final reader = tester.widget<EpubHtmlViewport>(viewport);
      final spans = tester.widgetList<ReadingMarkSpan>(
        find.byType(ReadingMarkSpan),
      );
      final boxes = spans.first.spans.boxes;
      for (final glyph in glyphs) {
        final offset = reader.source.text.indexOf(glyph);
        expect(
          reader.highlightParts!.any(
            (part) => part.start <= offset && offset < part.end,
          ),
          isTrue,
        );
        expect(
          boxes.any(
            (box) =>
                box.start <= offset &&
                offset < box.end &&
                box.glyphBounds(offset) != null,
          ),
          isTrue,
          reason: glyph,
        );
      }
      if (query == '東京') {
        final note = reader.source.text.indexOf('とう');
        expect(
          reader.highlightParts!.any(
            (part) => part.start <= note && note < part.end,
          ),
          isFalse,
        );
      }
    }
    await tester.tap(find.byTooltip('阅读菜单'));
    await _settle(tester);
    final input = find.byType(TextField);
    expect(tester.widget<TextField>(input).controller!.text, '東京');
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '第一章')).selected,
      isTrue,
    );
    await tester.tap(find.byTooltip('收起阅读菜单'));
    await _settle(tester);
    expect(find.text('1 / 1 项'), findsOneWidget);
    await tester.tap(find.byTooltip('退出检索导航'));
    await _settle(tester);
    expect(tester.widget<EpubHtmlViewport>(viewport).highlight, isNull);
    await tester.tap(find.byTooltip('阅读菜单'));
    await _settle(tester);
    expect(tester.widget<TextField>(input).controller!.text, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await _settle(tester);
  });
}

void _excerptRestores() {
  for (final publication in [false, true]) {
    testWidgets(
      'EPUB excerpt restores the selected word (${publication ? 'publication' : 'local'})',
      (tester) async {
        final fixture = (await tester.runAsync(
          () => _excerptFixture(publication),
        ))!;
        addTearDown(() async {
          await fixture.services.close();
          await fixture.services.root.delete(recursive: true);
        });
        Widget screen() => MaterialApp(
          home: RichReaderPage(
            repository: fixture.services.books,
            book: fixture.book,
            file: fixture.file,
            document: fixture.access,
          ),
        );
        final viewport = find.byType(EpubHtmlViewport);
        final passage = find
            .textContaining('Anchorword', findRichText: true)
            .last;
        Offset word() {
          final paragraph = tester.renderObject<RenderParagraph>(passage);
          final start = paragraph.text.toPlainText().indexOf('Anchorword');
          final box = paragraph
              .getBoxesForSelection(
                TextSelection(baseOffset: start + 2, extentOffset: start + 3),
              )
              .first;
          return paragraph.localToGlobal(box.toRect().center);
        }

        await _open(tester, screen(), viewport);
        final source = tester.widget<EpubHtmlViewport>(viewport).source;
        final offset = source.text.indexOf('Anchorword');
        expect(offset, greaterThan(0));
        expect(tester.getRect(viewport).contains(word()), isTrue);
        await tester.tap(find.byTooltip('阅读菜单'));
        await _settle(tester);
        await tester.tap(find.byTooltip('选择文本'));
        await _settle(tester);
        await tester.longPressAt(word());
        await _settle(tester);
        await tester.tap(find.text('添加摘录'));
        await _settle(tester);
        await tester.tap(find.text('记录当前位置'));
        await _settle(tester);
        final saved = await tester.runAsync(() async {
          final access = fixture.access;
          return access != null
              ? (await access.loadNotes()).single.sourceOffset
              : (await fixture.services.books.store.annotations(
                  fixture.book,
                )).single['offset'];
        });
        expect(saved, offset);
        await tester.pumpWidget(const SizedBox.shrink());
        await _settle(tester);
        await tester.runAsync(
          () => fixture.services.books.store.write(
            'books_reader_preferences',
            const ReaderPreferences(
              fontSize: 32,
              immersive: false,
              mode: ReaderTurnMode.scroll,
            ).toJson(),
          ),
        );
        await _open(tester, screen(), viewport);
        await tester.tap(find.byTooltip('阅读菜单'));
        await _settle(tester);
        await tester.tap(find.byTooltip('书签与笔记'));
        await _settle(tester);
        await tester.tap(find.text('Anchorword'));
        await _settle(tester);
        expect(tester.getRect(viewport).contains(word()), isTrue);
        await tester.pumpWidget(const SizedBox.shrink());
        await _settle(tester);
      },
    );
  }
}

Future<
  ({AppServices services, Book book, File file, RichDocumentAccess? access})
>
_excerptFixture(bool publication) async {
  final root = await Directory.systemTemp.createTemp('epub-excerpt-');
  final services = AppServices.scoped(root, AppDatabase.memory());
  await services.settings.load();
  await services.supervision.load();
  await services.books.store.write(
    'books_reader_preferences',
    const ReaderPreferences(
      immersive: false,
      mode: ReaderTurnMode.scroll,
    ).toJson(),
  );
  final archive = Archive()
    ..addFile(
      ArchiveFile.string('mimetype', 'application/epub+zip')
        ..compression = CompressionType.none,
    );
  for (final entry in ZipDecoder().decodeBytes(sampleEpub())) {
    archive.addFile(entry);
  }
  archive.addFile(
    ArchiveFile.string(
      'OEBPS/chapter.xhtml',
      '<h1>第一章</h1>${'<p>行前阅读文字。</p>' * 5}'
          '<p>Read this Anchorword in the original passage.</p>'
          '<p>alpha<br>beta</p><p><ruby>東<rt>とう</rt>京<rt>きょう</rt></ruby></p>'
          '${'<p>行后阅读文字。</p>' * 40}',
    ),
  );
  final original = await File(
    '${root.path}/excerpt.epub',
  ).writeAsBytes(ZipEncoder().encode(archive));
  if (!publication) {
    final book = await services.books.importLocal(original);
    return (
      services: services,
      book: book,
      file: services.books.documentFile(book, 'epub'),
      access: null,
    );
  }
  final module = services.publications;
  await module.workflow.importLocal(original);
  final holding = (await module.library.holdings()).single;
  final opened = await module.library.open(holding, CancellationToken());
  return (
    services: services,
    book: opened.book,
    file: opened.file,
    access: module.reading.access(
      opened.book,
      publicationReaderChapters(opened.book, opened.admission.chapters),
      opened.allowed,
      true,
      null,
    ),
  );
}

Future<void> _open(WidgetTester tester, Widget reader, Finder target) async {
  await tester.pumpWidget(reader);
  for (var i = 0; i < 250 && target.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  expect(
    target,
    findsOneWidget,
    reason: tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .join(', '),
  );
  await _settle(tester);
}

Future<void> _changeMode(WidgetTester tester, String mode) async {
  await tester.tap(find.byTooltip('阅读菜单'));
  await _settle(tester);
  await tester.tap(find.byTooltip('阅读样式'));
  await _settle(tester);
  await tester.tap(find.text('更多样式'));
  await _settle(tester);
  await tester.tap(find.widgetWithText(ChoiceChip, mode));
  await _settle(tester);
  tester.state<NavigatorState>(find.byType(Navigator)).pop();
  await _settle(tester);
  await tester.tap(find.byTooltip('收起阅读菜单'));
  await _settle(tester);
}

List<int> _modeFixture() {
  final archive = ZipDecoder().decodeBytes(sampleEpub(vertical: true));
  final package = archive.findFile('OEBPS/book.opf')!;
  archive.addFile(
    ArchiveFile.string(
      package.name,
      utf8
          .decode(package.content)
          .replaceFirst(
            '</manifest>',
            '<item id="b" href="second.xhtml"/></manifest>',
          )
          .replaceFirst('</spine>', '<itemref idref="b"/></spine>'),
    ),
  );
  archive.addFile(
    ArchiveFile.string(
      'OEBPS/second.xhtml',
      '<html><body><h1>第二章</h1><p>跨章后可读。</p></body></html>',
    ),
  );
  final body = List.generate(
    90,
    (i) => '<p>段落 $i 阅读示例文字，保留章节内的分页及位置。</p>',
  ).join();
  archive.addFile(
    ArchiveFile.string(
      'OEBPS/chapter.xhtml',
      '<html><head><link rel="stylesheet" href="style.css"/></head>'
          '<body><h1>第一章</h1>$body</body></html>',
    ),
  );
  return ZipEncoder().encode(archive);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 60; i++) {
    await tester.pump(const Duration(milliseconds: 40));
    if (!tester.binding.hasScheduledFrame) return;
    if (find.byType(CircularProgressIndicator).evaluate().isNotEmpty) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  }
  expect(
    tester.binding.hasScheduledFrame,
    isFalse,
    reason: "Reader never settled",
  );
}

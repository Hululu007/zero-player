import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/book_mixed_content.dart';
import 'package:zero_player/features/books/data/rich_book.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_image_chapter.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/data/epub_source.dart';
import 'package:zero_player/features/books/presentation/reader_input.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/books/presentation/vertical_book_text.dart';

import '../../test_support/local_book_fixtures.dart';

void main() {
  _searchProjection();
  _verticalBlocks();
  _comicTargets();
  _longChapterSearch();
  _automationCapabilities();
}

void _automationCapabilities() {
  testWidgets(
    'reader settings expose each format’s actual automation controls',
    (tester) async {
      for (final (pdf, comic, vertical, interval) in [
        (false, false, false, null),
        (false, false, true, '翻页间隔（秒）'),
        (true, false, false, '自动滚屏间隔（秒）'),
        (false, true, false, null),
      ]) {
        final mode = comic ? ReaderTurnMode.curl : ReaderTurnMode.scroll;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                return TextButton(
                  child: const Text('打开设置'),
                  onPressed: () => showReaderSettings(
                    context,
                    ReaderPreferences(mode: mode, autoEnabled: true),
                    (_) {},
                    pdf: pdf,
                    comic: comic,
                    rich: !comic,
                    verticalEpub: vertical,
                  ),
                );
              },
            ),
          ),
        );
        await tester.tap(find.text('打开设置'));
        await tester.pumpAndSettle();
        final automation = tester.widget<SwitchListTile>(
          find.widgetWithText(SwitchListTile, '自动阅读'),
        );
        expect(automation.onChanged == null, comic);
        expect(
          find.text('滚动速度'),
          !pdf && !comic && !vertical ? findsOneWidget : findsNothing,
        );
        if (interval != null) expect(find.text(interval), findsOneWidget);
        if (comic) {
          expect(
            tester
                .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '仿真翻页'))
                .onSelected,
            isNull,
          );
          expect(
            tester
                .widget<ChoiceChip>(
                  find.widgetWithText(ChoiceChip, ReaderTurnMode.slide.label),
                )
                .selected,
            isTrue,
          );
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }
    },
  );
}

void _searchProjection() {
  test('EPUB search joins explicit breaks and maps ruby base text', () {
    const html =
        '<p>alpha<br>beta</p>'
        '<p><ruby>東<rt>とう</rt>京<rt>きょう</rt></ruby></p>';
    final original = EpubSource(html).text;
    final search = EpubSource.searchText(html);
    expect(search.text, 'alpha beta\u0000東京');
    expect(original, 'alpha\uFFFCbeta東とう京きょう');
    expect(search.sourceRange(0, 10), (start: 0, end: 10));
    expect(search.sourceParts(11, 13), [
      (start: original.indexOf('東'), end: original.indexOf('東') + 1),
      (start: original.indexOf('京'), end: original.indexOf('京') + 1),
    ]);
  });
}

void _verticalBlocks() {
  testWidgets('vertical EPUB reveals long code and wide table hits', (
    tester,
  ) async {
    final archive = ZipDecoder().decodeBytes(sampleEpub(vertical: true));
    archive.addFile(
      ArchiveFile.string(
        'OEBPS/chapter.xhtml',
        '<html><body style="writing-mode:vertical-rl"><p>開始</p>'
            '<pre>${List.generate(40, (i) => '    Code row $i').join('\n')}</pre>'
            '<table border="1" style="border-spacing: 36px">${List.generate(30, (i) => '<tr>${'<td>WWWW</td>' * 12}<td>Table row $i</td></tr>').join()}</table>'
            '</body></html>',
      ),
    );
    final section = readRichEpub(ZipEncoder().encode(archive)).single;
    expect(section.vertical, isTrue);
    final source = EpubSource(section.html);
    final key = GlobalKey<VerticalBookTextState>();
    await tester.pumpWidget(
      MaterialApp(
        home: Center(
          child: SizedBox(
            width: 350,
            height: 420,
            child: VerticalBookText(
              key: key,
              text: source.text,
              html: source.htmlContent,
              source: source,
              style: const TextStyle(fontSize: 18),
              onBoundary: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final target in ['Code row 39', 'Table row 29', 'Code row 38']) {
      key.currentState!.seek(0, offset: source.text.indexOf(target));
      final match = find.textContaining(target, findRichText: true);
      for (var frame = 0; frame < 80 && match.evaluate().isEmpty; frame++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      await tester.pumpAndSettle();
      final paragraph = tester.renderObject<RenderParagraph>(match.last);
      final localOffset = paragraph.text.toPlainText().indexOf(target);
      final glyph = paragraph
          .getBoxesForSelection(
            TextSelection(
              baseOffset: localOffset,
              extentOffset: localOffset + 1,
            ),
          )
          .first;
      expect(
        tester
            .getRect(find.byKey(key))
            .contains(paragraph.localToGlobal(glyph.toRect().center)),
        isTrue,
        reason: target,
      );
      if (target.startsWith('Table')) {
        final scrollables = find.descendant(
          of: find.byType(ReaderPageScroll),
          matching: find.byType(Scrollable),
        );
        final axes = tester
            .stateList<ScrollableState>(scrollables)
            .where((state) => state.position.pixels > 0)
            .map((state) => state.position.axis);
        expect(
          axes,
          containsAll([Axis.horizontal, Axis.vertical]),
          reason: tester
              .stateList<ScrollableState>(scrollables)
              .map(
                (s) =>
                    '${s.position.axis}:${s.position.pixels}/${s.position.maxScrollExtent}',
              )
              .join(', '),
        );
      }
    }
  });
}

void _comicTargets() {
  for (final mode in [ReaderTurnMode.slide, ReaderTurnMode.scroll]) {
    testWidgets('mixed comic jumps to image 40 and can go back in ${mode.name}', (
      tester,
    ) async {
      final images = List.generate(60, (i) => Uri.parse('test:image-${i + 1}'));
      final parts = [
        for (final (index, image) in images.indexed) ...[
          if (index == 39) const BookTextSegment('段落位于第 40 张图之前'),
          BookImageSegment(image),
        ],
      ];
      final key = GlobalKey<BookImageChapterState>();
      var position = -1;
      final bytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGP4z8DwH4QZYAwAR8oH+WdZbrcAAAAASUVORK5CYII=',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: BookImageChapter(
            key: key,
            loadImage: (_, _) async => bytes,
            images: images,
            segments: parts,
            onNext: null,
            onPartChanged: (value) => position = value,
            mode: mode,
            animate: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      key.currentState!.jumpToPart(40);
      await tester.pumpAndSettle();
      expect(position, 40);
      key.currentState!.turn(-1);
      await tester.pumpAndSettle();
      expect(position, lessThan(40));
      key.currentState!.jump(true);
      await tester.pumpAndSettle();
      expect(find.text('本章已读完'), findsOneWidget);
      expect(find.text('下一章'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}

void _longChapterSearch() {
  testWidgets('chapter search reaches and highlights match 400', (
    tester,
  ) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('reader-find-results-'),
    ))!;
    final services = AppServices.scoped(root, AppDatabase.memory());
    addTearDown(() async {
      await tester.runAsync(() async {
        await services.close();
        await root.delete(recursive: true);
      });
    });
    final book = Book(
      'local',
      BookKind.text,
      '长章查找',
      '',
      Uri.parse('book:find'),
    );
    final chapter = BookChapter('第一章', Uri.parse('book:find#1'));
    final body = List.generate(
      400,
      (i) => '这是一行正文 index ${i + 1} keyword',
    ).join('\n');
    await tester.runAsync(() async {
      await services.settings.load();
      await services.supervision.load();
      await services.books.store.saveText(book, chapter, body);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: BookReaderPage(
          repository: services.books,
          book: book,
          chapters: [chapter],
          initial: chapter,
        ),
      ),
    );
    final viewport = find.byType(ReaderViewport);
    for (var frame = 0; frame < 80 && viewport.evaluate().isEmpty; frame++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('阅读菜单'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('章内查找'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, '输入正文关键词'),
      'keyword',
    );
    await tester.pumpAndSettle();
    expect(find.text('1–300 条'), findsOneWidget);
    await tester.tap(find.byTooltip('下一批匹配'));
    await tester.pumpAndSettle();
    expect(find.text('301–400 条 · 已到章末'), findsOneWidget);
    final last = find.byWidgetPredicate((widget) {
      if (widget is! ListTile || widget.title is! Text) return false;
      final span = (widget.title! as Text).textSpan;
      return span is TextSpan &&
          span.children?.first.toPlainText().endsWith('index 400 ') == true;
    });
    final list = find
        .descendant(
          of: find.byType(ListView),
          matching: find.byType(Scrollable),
        )
        .last;
    await tester.scrollUntilVisible(last, 330, scrollable: list);
    await tester.tap(last.first);
    await tester.pumpAndSettle();
    final reader = tester.widget<ReaderViewport>(viewport);
    expect(reader.highlight?.start, reader.text.lastIndexOf('keyword'));
    await tester.pumpWidget(const SizedBox());
  });
}

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/epub_html_viewport.dart';
import 'package:zero_player/features/books/presentation/epub_page_layout.dart';
import 'package:zero_player/features/books/data/epub_source.dart';
import 'package:zero_player/features/books/presentation/reader_curl.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/books/presentation/reading_mark_span.dart';

const _palette = ReaderPalette(Colors.white, Colors.black, Colors.blue);

void main() {
  _longEpubBlocks();
  _wheelBursts();
  for (final mode in ReaderTurnMode.values) {
    _turnWithSelection(mode);
  }
}

void _longEpubBlocks() {
  for (final pre in [false, true]) {
    testWidgets(
      'EPUB paginates a long ${pre ? 'code block' : 'paragraph'} by line',
      (tester) async {
        final body = pre
            ? List.generate(60, (i) => '    Code line $i').join('\n')
            : List.generate(110, (i) {
                final ruby = i == 15 ? '<ruby>漢<rt>かん</rt></ruby>' : '';
                return '第$i行$ruby'
                    '文字用来验证分页时保持完整。';
              }).join();
        final source = EpubSource(pre ? '<pre>$body</pre>' : '<p>$body</p>');
        final key = GlobalKey<EpubHtmlViewportState>();
        final anchors = <int?>[];
        Widget reader(int? offset) => MaterialApp(
          home: Center(
            child: SizedBox(
              width: 420,
              height: 380,
              child: EpubHtmlViewport(
                key: key,
                source: source,
                preferences: const ReaderPreferences(
                  fontSize: 16,
                  lineHeight: 1.6,
                ),
                palette: _palette,
                sourceOffset: offset,
                legacyPixels: null,
                initialFraction: 0,
                onProgress: (offset, _, _) => anchors.add(offset),
                onBoundary: (_) {},
                onLink: (_) => true,
                onSelectionChanged: (_) {},
                selectionMenu: (_, _) => const SizedBox(),
              ),
            ),
          ),
        );
        await tester.pumpWidget(reader(null));
        await tester.pumpAndSettle();
        final state = key.currentState!;
        expect(state.pageCount, greaterThan(3));
        expect(anchors.last, isNotNull);
        _expectWholeLines(tester, key);
        var previous = anchors.last!;
        int? secondPage;
        for (var page = 2; page <= state.pageCount; page++) {
          state.turn(1, immediate: true);
          await tester.pumpAndSettle();
          expect(state.pageNumber, page);
          _expectWholeLines(tester, key);
          expect(anchors.last, greaterThan(previous), reason: 'page $page');
          if (pre) {
            expect(
              source.text.substring(anchors.last!).trimLeft(),
              startsWith('Code line'),
            );
          }
          previous = anchors.last!;
          if (page == 2) secondPage = previous;
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        await tester.pumpWidget(reader(secondPage));
        await tester.pumpAndSettle();
        expect(key.currentState!.pageNumber, 2);
        expect(anchors.last, secondPage);
        _expectWholeLines(tester, key);
      },
    );
  }
}

void _expectWholeLines(WidgetTester tester, GlobalKey key) {
  final clip = find.byWidgetPredicate(
    (w) => w is ClipRect && w.clipper is EpubPageClip,
  );
  final pageTop = tester.getTopLeft(find.byKey(key)).dy;
  final pageBottom =
      pageTop + (tester.widget<ClipRect>(clip).clipper! as EpubPageClip).height;
  final span = tester
      .widgetList<ReadingMarkSpan>(find.byType(ReadingMarkSpan))
      .first;
  var visible = 0;
  for (final box in span.spans.boxes) {
    final paragraph = box.paragraph;
    if (paragraph == null) continue;
    final length = paragraph.text.toPlainText().length;
    for (final line in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: 0, extentOffset: length),
    )) {
      final start = paragraph.localToGlobal(Offset(0, line.top)).dy;
      final end = paragraph.localToGlobal(Offset(0, line.bottom)).dy;
      if (start >= pageBottom - .05 || end <= pageTop + .05) continue;
      expect(start, greaterThanOrEqualTo(pageTop - .05));
      expect(end, lessThanOrEqualTo(pageBottom + .05));
      visible++;
    }
  }
  expect(visible, greaterThan(0));
}

void _wheelBursts() {
  for (final mode in [
    ReaderTurnMode.slide,
    ReaderTurnMode.curl,
    ReaderTurnMode.vertical,
  ]) {
    testWidgets('fast wheel advances each page in ${mode.name}', (
      tester,
    ) async {
      final key = GlobalKey<ReaderViewportState>();
      var page = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ReaderTapZones(
              horizontal: mode.horizontal,
              turnOnWheel: (_) => true,
              prioritizeWheel: true,
              selectionActive: () => false,
              onTurn: (direction) => key.currentState!.turn(direction),
              onWheelTurn: (direction) =>
                  key.currentState!.turn(direction, immediate: true),
              onMenu: () {},
              child: ReaderViewport(
                key: key,
                text: List.filled(300, '一段用于验证快速翻页的正文。').join('\n'),
                titleLength: 0,
                style: const TextStyle(fontSize: 20),
                palette: _palette,
                mode: mode,
                animate: true,
                texture: false,
                margin: 20,
                initial: readerProgress(0),
                onProgress: (value) => page = value.page,
                canCross: (_) => false,
                onBoundary: (_) {},
                onSelection: (_) {},
                onAnnotate: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final first = page;
      Future<void> wheel(
        int ms,
        double delta, {
        PointerDeviceKind kind = PointerDeviceKind.mouse,
      }) => tester.sendEventToBinding(
        PointerScrollEvent(
          timeStamp: Duration(milliseconds: ms),
          kind: kind,
          position: const Offset(400, 300),
          scrollDelta: Offset(0, delta),
        ),
      );
      await wheel(0, 20);
      expect(page, first);
      for (var i = 1; i <= 4; i++) {
        await wheel(i * 50, i.isEven ? 60 : 120);
        await tester.pump(const Duration(milliseconds: 50));
        expect(page, first + i);
      }
      await wheel(250, 120, kind: PointerDeviceKind.trackpad);
      expect(page, first + 4);
    });
  }
}

void _turnWithSelection(ReaderTurnMode mode) {
  testWidgets('explicit page commands end selection in ${mode.name}', (
    tester,
  ) async {
    final fixture = (await tester.runAsync(() async {
      final root = await Directory.systemTemp.createTemp(
        'reader-selection-turn-',
      );
      final app = AppServices.scoped(root, AppDatabase.memory());
      final book = Book(
        'local',
        BookKind.text,
        '长章选区',
        '',
        Uri.parse('book:select'),
      );
      final chapter = BookChapter('第一章', Uri.parse('book:select#1'));
      await app.settings.load();
      await app.supervision.load();
      await app.books.store.write(
        'books_reader_preferences',
        ReaderPreferences(mode: mode, immersive: false).toJson(),
      );
      await app.books.store.saveText(
        book,
        chapter,
        List.filled(240, '选区所在的正文，用于验证翻页和滚轮。').join('\n'),
      );
      return (app: app, book: book, chapter: chapter);
    }))!;
    addTearDown(() async {
      await tester.runAsync(() async {
        await fixture.app.close();
        await fixture.app.root.delete(recursive: true);
      });
    });
    await tester.pumpWidget(
      MaterialApp(
        home: BookReaderPage(
          repository: fixture.app.books,
          book: fixture.book,
          chapters: [fixture.chapter],
          initial: fixture.chapter,
        ),
      ),
    );
    final viewport = find.byType(ReaderViewport);
    for (var frame = 0; frame < 100 && viewport.evaluate().isEmpty; frame++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    num position() => switch (mode) {
      ReaderTurnMode.curl =>
        tester.widget<ReaderCurl>(find.byType(ReaderCurl)).page,
      ReaderTurnMode.scroll =>
        tester
            .state<ScrollableState>(
              find
                  .descendant(of: viewport, matching: find.byType(Scrollable))
                  .first,
            )
            .position
            .pixels,
      _ => tester.widget<PageView>(find.byType(PageView)).controller!.page!,
    };
    Future<void> select() async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      final paper = tester.getRect(viewport);
      final text = find
          .textContaining('选区所在的正文', findRichText: true)
          .hitTestable()
          .first;
      final box = tester.getRect(text);
      final from = Offset(
        box.left + 4,
        (box.top + 25).clamp(paper.top + 38, paper.bottom - 40),
      );
      final drag = await tester.startGesture(
        from,
        kind: PointerDeviceKind.mouse,
      );
      await drag.moveBy(const Offset(45, 0));
      await drag.moveBy(const Offset(70, 0));
      await drag.up();
      await tester.pumpAndSettle();
      final span = tester
          .widgetList<ReadingMarkSpan>(find.byType(ReadingMarkSpan))
          .first;
      expect(span.spans.selectedRange(), isNotNull);
      expect(find.text('完成选择'), findsOneWidget);
    }

    await select();
    var before = position();
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pumpAndSettle();
    expect(position(), greaterThan(before));
    expect(find.text('完成选择'), findsNothing);

    await select();
    before = position();
    final paper = tester.getRect(viewport);
    await tester.tapAt(
      Offset(paper.right - 6, paper.center.dy),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
    expect(position(), greaterThan(before));
    expect(find.text('完成选择'), findsNothing);

    await select();
    before = position();
    await tester.sendEventToBinding(
      PointerScrollEvent(
        kind: PointerDeviceKind.mouse,
        position: paper.center,
        scrollDelta: const Offset(0, 120),
      ),
    );
    await tester.pumpAndSettle();
    expect(position(), greaterThan(before));
    expect(find.text('完成选择'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

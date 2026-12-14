import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_page_route.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('novel page turn, explicit selection, spacing and speech setup', (
    tester,
  ) async {
    final root = await Directory.systemTemp.createTemp('novel-reader-');
    final services = AppServices.scoped(root, AppDatabase.memory());
    addTearDown(() async {
      await services.close();
      await root.delete(recursive: true);
    });
    await services.settings.load();
    await services.supervision.load();
    final books = services.books;
    final book = Book(
      'local',
      BookKind.text,
      '阅读样书',
      '',
      Uri.parse('book:sample'),
    );
    final chapter = BookChapter('第一章', Uri.parse('book:sample#1'));
    await books.store.saveText(
      book,
      chapter,
      List.filled(120, '灯光从窗里透出来，照亮了门前的石阶。').join('\n'),
    );
    await books.store.write(
      'books_reader_preferences',
      const ReaderPreferences(immersive: false, paragraphSpacing: 12).toJson(),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  BookPageRoute<void>(
                    edgeBack: false,
                    builder: (_) => BookReaderPage(
                      repository: books,
                      book: book,
                      chapters: [chapter],
                      initial: chapter,
                    ),
                  ),
                ),
                child: const Text('打开样书'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开样书'));
    await tester.pumpAndSettle();
    final view = find.byType(ReaderViewport);
    for (var i = 0; i < 80 && view.evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(tester.widget<ReaderViewport>(view).paragraphSpacing, 12);
    if (Platform.isWindows) {
      await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    } else {
      final area = tester.getRect(view);
      final drag = await tester.startGesture(
        Offset(area.right - 60, area.center.dy),
      );
      await tester.pump(const Duration(milliseconds: 750));
      await drag.moveBy(const Offset(-32, 0));
      await drag.moveBy(Offset(-area.width * .77, 0));
      await drag.up();
    }
    await tester.pumpAndSettle();
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 1);
    expect(find.text('完成选择'), findsNothing);
    Future<void> tap(String tip) async {
      await tester.tap(find.byTooltip(tip).hitTestable());
      await tester.pumpAndSettle();
    }

    await tester.tapAt(tester.getCenter(view));
    await tester.pumpAndSettle();
    await tap('选择文本');
    final passage = find
        .textContaining('灯光从窗里', findRichText: true)
        .hitTestable()
        .first;
    final paragraph = tester.renderObject<RenderParagraph>(passage);
    final index = paragraph.text.toPlainText().indexOf('灯光从窗里');
    final box = paragraph
        .getBoxesForSelection(
          TextSelection(baseOffset: index + 3, extentOffset: index + 4),
        )
        .first;
    final word = paragraph.localToGlobal(box.toRect().center);
    if (Platform.isWindows) {
      final mouse = await tester.startGesture(
        word,
        kind: PointerDeviceKind.mouse,
      );
      await mouse.moveBy(const Offset(40, 0));
      await mouse.moveBy(const Offset(60, 0));
      await mouse.up();
    } else {
      final hold = await tester.startGesture(word);
      await tester.pump(const Duration(milliseconds: 800));
      await hold.up();
    }
    await tester.pumpAndSettle();
    expect(tester.state<ReaderViewportState>(view).selectionOffset, isNotNull);
    expect(find.textContaining('已选 '), findsOneWidget);
    if (Platform.isAndroid) {
      await tester.dragFrom(
        Offset(6, tester.getCenter(view).dy),
        const Offset(140, 0),
      );
    } else {
      await tester.tap(find.text('完成选择'));
    }
    await tester.pumpAndSettle();
    expect(tester.widget<PageView>(find.byType(PageView)).controller!.page, 1);
    await tap('阅读菜单');
    await tester.longPress(find.byTooltip('从当前位置朗读'));
    await tester.pumpAndSettle();
    expect(find.text('朗读设置'), findsOneWidget);
    await tester.tap(find.text('30 分钟'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '30 分钟'))
          .selected,
      isTrue,
    );
    if (Platform.isAndroid) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('朗读设置'), findsNothing);
      final screen = tester.getRect(find.byType(BookReaderPage));
      await tester.dragFrom(
        Offset(screen.right - 6, screen.center.dy),
        const Offset(-140, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('打开样书'), findsOneWidget);
      expect(view, findsNothing);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}

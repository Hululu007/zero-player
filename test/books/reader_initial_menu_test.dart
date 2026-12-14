import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';

void main() {
  testWidgets(
    'a tool selected while the first text layout settles still opens',
    (tester) async {
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('reader-menu-'),
      ))!;
      final services = AppServices.scoped(root, AppDatabase.memory());
      addTearDown(() async {
        await tester.runAsync(() async {
          await services.close();
          await root.delete(recursive: true);
        });
      });
      await services.settings.load();
      await services.supervision.load();
      final book = Book(
        'local',
        BookKind.text,
        '长章阅读',
        '',
        Uri.parse('book:menu'),
      );
      final chapter = BookChapter('第一章', Uri.parse('book:menu#1'));
      await services.books.store.saveTexts(book, {
        chapter: '远航的船只逐一靠岸。' * 3000,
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
      for (var i = 0; i < 20 && viewport.evaluate().isEmpty; i++) {
        await tester.pump();
      }
      expect(viewport, findsOneWidget);
      final pages = find.descendant(
        of: viewport,
        matching: find.byType(PageView),
      );
      expect(pages, findsNothing);
      await tester.tap(find.byTooltip('阅读菜单'));
      await tester.pump();
      await tester.tap(find.byTooltip('标注与笔记'));
      await tester.pumpAndSettle();
      expect(pages, findsOneWidget);
      await tester.tap(find.text('添加书签或笔记'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AlertDialog, '添加书签或笔记'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}

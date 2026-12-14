import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_page_route.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';

import '../../test_support/verified_temp_directory.dart';

void main() {
  for (final mode in ReaderTurnMode.values) {
    testWidgets('Android $mode keeps taps, page turns and edge back separate', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final temp = (await tester.runAsync(
        () => VerifiedTempDirectory.create('reader-back-'),
      ))!;
      final services = AppServices.scoped(temp.directory, AppDatabase.memory());
      addTearDown(() async {
        await tester.runAsync(() async {
          await services.close();
          await temp.delete();
        });
      });
      await services.settings.load();
      await services.supervision.load();
      final book = Book(
        'local',
        BookKind.text,
        '阅读样书',
        '',
        Uri.parse('book:back'),
      );
      final chapter = BookChapter('第一章', Uri.parse('book:back#1'));
      await services.books.store.saveText(
        book,
        chapter,
        List.filled(90, '一段用于验证手势与进度的正文。').join('\n'),
      );
      await services.books.store.write(
        readerPreferencesKey,
        ReaderPreferences(immersive: false, mode: mode).toJson(),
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
                        repository: services.books,
                        book: book,
                        chapters: [chapter],
                        initial: chapter,
                      ),
                    ),
                  ),
                  child: const Text('读书'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('读书'));
      await tester.pumpAndSettle();
      final view = find.byType(ReaderViewport);
      final area = tester.getRect(view);
      final left = Offset(5, area.center.dy);
      final right = Offset(355, area.center.dy);
      if (mode.horizontal) {
        await tester.tapAt(right);
        await tester.pumpAndSettle();
        expect(find.textContaining('2 /'), findsOneWidget);
        await tester.dragFrom(left, const Offset(40, 0));
        await tester.pumpAndSettle();
        expect(find.textContaining('2 /'), findsOneWidget);
        await tester.dragFrom(
          area.centerLeft + const Offset(65, 0),
          const Offset(255, 0),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('1 /'), findsOneWidget);
      } else {
        await tester.dragFrom(left, const Offset(15, -410));
        await tester.pumpAndSettle();
        expect(view, findsOneWidget);
        expect(find.byTooltip('选择文本'), findsNothing);
      }

      await tester.tapAt(area.center);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('选择文本').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('完成选择'), findsOneWidget);
      await tester.dragFrom(right, const Offset(-135, 0));
      await tester.pumpAndSettle();
      expect(find.text('完成选择'), findsNothing);
      expect(view, findsOneWidget);
      if (mode.horizontal) expect(find.textContaining('1 /'), findsOneWidget);
      await tester.dragFrom(left, const Offset(135, 0));
      await tester.pumpAndSettle();
      expect(view, findsNothing);
      expect(find.text('读书'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }
}

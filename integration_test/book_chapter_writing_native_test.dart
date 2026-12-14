import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:zero_player/features/books/data/book_catalog_rebuild.dart';
import 'package:zero_player/features/books/presentation/book_detail_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';

import '../test_support/book_chapter_writer_fixture.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('partial catalog, AI gap draft, save and read independently', (
    tester,
  ) async {
    final f = ChapterWriterFixture();
    await f.init();
    addTearDown(f.close);
    final books = f.app.books;
    final rebuild = BookCatalogRebuild(books);
    var skipped = 0;
    final catalog = await rebuild.rebuild(
      (await books.store.entry(f.book))!,
      await rebuild.rules(f.book),
      f.token,
      available: () => true,
      onSkipped: (count) => skipped = count,
    );
    expect(skipped, 1);
    expect(catalog, hasLength(2));
    await tester.pumpWidget(
      MaterialApp(
        home: BookDetailPage(services: f.app, initial: f.book),
      ),
    );
    // A non-opaque consent dialog can keep the underlying progress indicator running.
    // Wait for the next control, not for every animation to finish.
    Future<void> waitFor(Finder finder) async {
      for (
        var attempt = 0;
        attempt < 120 && finder.evaluate().isEmpty;
        attempt++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        finder,
        findsWidgets,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((e) => e.data)
            .join(' '),
      );
      await tester.pump(const Duration(milliseconds: 350));
    }

    Future<void> tap(String label) async {
      final finder = find.text(label);
      await waitFor(finder);
      await tester.ensureVisible(finder.last);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(finder.last);
      await tester.pump(const Duration(milliseconds: 350));
    }

    await tap('AI 续写与补章');
    await tap('核对材料并生成');
    await tap('同意此用途');
    await tap('准备模型请求');
    await tap('预览请求');
    expect(f.requests, isEmpty);
    await tap('确认执行一次');
    await tap('带回草稿编辑');
    expect(f.requests.single, contains('船队进入海湾。'));
    await waitFor(find.text('保存为 AI 章节'));
    expect(find.text('信纸上画着一艘帆船。'), findsOneWidget);
    await tap('保存为 AI 章节');
    await waitFor(find.text('已保存的 AI 章节 · 1'));
    await tap('第2章');
    await waitFor(find.byType(ReaderViewport));
    expect(find.text('AI 补章 · 第2章'), findsOneWidget);
    expect(await books.store.savedText(f.book), hasLength(2));
    expect(await rebuild.catalog(f.book), hasLength(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

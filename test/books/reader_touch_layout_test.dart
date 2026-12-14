import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';

void main() {
  const body = 'alpha first\nbeta second\nthird line\nfourth line\nfifth line';
  const palette = ReaderPalette(Colors.white, Colors.black, Colors.blue);
  Widget reader({
    double spacing = 0,
    bool selecting = false,
    ReaderTurnMode mode = ReaderTurnMode.slide,
    ValueChanged<String>? selected,
    ValueChanged<ReaderProgress>? moved,
  }) => MaterialApp(
    home: Scaffold(
      body: SizedBox(
        width: 400,
        height: 128,
        child: ReaderViewport(
          text: body,
          titleLength: 0,
          style: const TextStyle(fontSize: 20, height: 1.4),
          palette: palette,
          mode: mode,
          animate: false,
          texture: false,
          margin: 16,
          paragraphSpacing: spacing,
          initial: readerProgress(0),
          onProgress: moved ?? (_) {},
          canCross: (_) => false,
          onBoundary: (_) {},
          onSelection: selected ?? (_) {},
          onAnnotate: null,
          onMark: (_, _) {},
          selecting: selecting,
        ),
      ),
    ),
  );

  test('paragraph gap round trips and older settings keep original layout', () {
    expect(ReaderPreferences.fromJson({}).paragraphSpacing, 0);
    final prefs = const ReaderPreferences().copyWith(paragraphSpacing: 12);
    expect(ReaderPreferences.fromJson(prefs.toJson()).paragraphSpacing, 12);
    expect(
      ReaderPreferences.fromJson({'paragraphSpacing': 999}).paragraphSpacing,
      32,
    );
  });

  testWidgets(
    'spacing changes real page boundaries and preserves source positions',
    (tester) async {
      ReaderProgress? progress;
      await tester.pumpWidget(reader(moved: (p) => progress = p));
      await tester.pumpAndSettle();
      final before = progress!.pages;
      await tester.pumpWidget(reader(spacing: 24, moved: (p) => progress = p));
      await tester.pumpAndSettle();
      expect(progress!.pages, greaterThan(before));
      expect(
        find.text('alpha first\nbeta second', findRichText: true),
        findsOneWidget,
      );
      await tester.drag(find.byType(PageView), const Offset(-310, 0));
      await tester.pumpAndSettle();
      expect(progress!.offset, body.indexOf('third'));
    },
  );

  for (final mode in [ReaderTurnMode.slide, ReaderTurnMode.scroll]) {
    testWidgets(
      'held drag still turns in $mode, explicit selection retains position',
      (tester) async {
        String selection = '';
        Widget page(bool selecting) => reader(
          mode: mode,
          selecting: selecting,
          selected: (s) => selection = s,
        );
        await tester.pumpWidget(page(false));
        await tester.pumpAndSettle();
        expect(find.byType(SelectionArea), findsNothing);
        final start =
            tester.getTopLeft(
              find.textContaining('alpha', findRichText: true),
            ) +
            const Offset(80, 14);
        final gesture = await tester.startGesture(start);
        await tester.pump(const Duration(milliseconds: 800));
        await gesture.moveBy(
          mode == ReaderTurnMode.slide
              ? const Offset(-30, 0)
              : const Offset(0, -24),
        );
        await gesture.moveBy(
          mode == ReaderTurnMode.slide
              ? const Offset(-300, 0)
              : const Offset(0, -36),
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(selection, isEmpty);
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        expect(position.pixels, greaterThan(0));
        final before = position.pixels;
        await tester.pumpWidget(page(true));
        await tester.pumpAndSettle();
        expect(find.byType(SelectionArea), findsOneWidget);
        expect(position.pixels, before);
        await tester.longPressAt(const Offset(52, 40));
        await tester.pumpAndSettle();
        expect(selection, isNotEmpty);
        expect(
          tester
              .state<ReaderViewportState>(find.byType(ReaderViewport))
              .selectionOffset,
          isNotNull,
        );
        tester
            .state<ReaderViewportState>(find.byType(ReaderViewport))
            .clearSelection();
        await tester.pumpWidget(page(false));
        await tester.pumpAndSettle();
        expect(position.pixels, before);
      },
      variant: const TargetPlatformVariant({TargetPlatform.android}),
    );
  }
}

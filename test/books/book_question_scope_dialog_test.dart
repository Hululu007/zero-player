import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/presentation/book_question_scope_dialog.dart';

void main() {
  testWidgets('a narrow reader can find and select a chapter with large text', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 560);
    tester.view.viewInsets = const FakeViewPadding(bottom: 190);
    addTearDown(tester.view.reset);
    final access = ValueNotifier(true);
    addTearDown(access.dispose);
    final chapters = {
      for (var number = 1; number < 10000; number++) number: '桥边 $number',
      10000: '远方岛屿',
    };
    List<int>? selected;
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                selected = await chooseBookQuestionChapters(
                  context,
                  chapters: chapters,
                  current: 1,
                  allowed: () => access.value,
                  changes: access,
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.enterText(find.byType(TextField), '10000');
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    final result = find.widgetWithText(CheckboxListTile, '远方岛屿');
    await tester.scrollUntilVisible(
      result,
      65,
      scrollable: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    );
    await tester.pumpAndSettle();
    expect(result.hitTestable(), findsOneWidget);
    await tester.tap(result.hitTestable());
    await tester.pumpAndSettle();
    await tester.tap(find.text('核对问答范围'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(selected, [1, 10000]);
  });
}

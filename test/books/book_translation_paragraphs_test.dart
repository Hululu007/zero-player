import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/domain/book_adopted_translation.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/books/domain/reading_mark.dart';
import 'package:zero_player/features/books/presentation/book_adopted_translations_dialog.dart';
import 'package:zero_player/features/books/presentation/book_bilingual_paragraph.dart';
import 'package:zero_player/features/books/presentation/book_translation_navigation.dart';
import 'package:zero_player/features/books/presentation/book_translation_paragraphs.dart';

void main() {
  testWidgets(
    'scrolling and reflow preserve the leading source paragraph',
    _reflow,
  );
  testWidgets(
    'far paragraph targets and scoped bookmarks use source offsets',
    _bookmarks,
  );
  testWidgets(
    'revocation hides the open paragraph picker and its saved bookmarks',
    _revokePicker,
  );
  testWidgets(
    'paragraph numbers remain usable when the bookmark store is unreadable',
    _unavailableBookmarks,
  );
}

Finder _paragraphNumber() => find
    .byWidgetPredicate(
      (widget) =>
          widget is Text && RegExp(r'^第 \d+ 段$').hasMatch(widget.data ?? ''),
    )
    .hitTestable();

int _currentParagraph(WidgetTester tester) {
  final text = tester.widget<Text>(_paragraphNumber()).data!;
  return int.parse(text.split(' ')[1]) - 1;
}

Finder _original(int index) => find.widgetWithText(
  SelectableText,
  _TranslationDialogFixture.original(index),
);

Finder _translation(int index) => find.widgetWithText(
  SelectableText,
  _TranslationDialogFixture.translated(index),
);

Future<void> _reflow(WidgetTester tester) async {
  final fixture = _TranslationDialogFixture();
  await fixture.open(tester, initial: 14);
  expect(_currentParagraph(tester), 14);
  expect(
    tester.getTopLeft(_translation(14)).dy,
    closeTo(tester.getTopLeft(_original(14)).dy, 1),
  );
  expect(
    tester.getTopLeft(_original(14)).dx,
    greaterThan(tester.getTopLeft(_translation(14)).dx + 200),
  );
  final list = find.descendant(
    of: find.byType(BookTranslationParagraphs),
    matching: find.byType(CustomScrollView),
  );
  await tester.drag(list, const Offset(0, -405));
  await tester.pumpAndSettle();
  final scrolled = _currentParagraph(tester);
  expect(scrolled, greaterThan(14));

  await tester.tap(find.widgetWithText(ChoiceChip, '仅译文'));
  await tester.pumpAndSettle();
  expect(_currentParagraph(tester), scrolled);
  expect(_translation(scrolled), findsOneWidget);
  expect(_original(scrolled), findsNothing);
  await tester.tap(find.widgetWithText(ChoiceChip, '原文'));
  await tester.pumpAndSettle();
  expect(_currentParagraph(tester), scrolled);
  expect(_original(scrolled), findsOneWidget);
  expect(_translation(scrolled), findsNothing);
  await tester.tap(find.widgetWithText(ChoiceChip, '双语'));
  await tester.pumpAndSettle();
  tester.view.physicalSize = const Size(320, 640);
  tester.platformDispatcher.textScaleFactorTestValue = 2;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpAndSettle();
  expect(_currentParagraph(tester), scrolled);
  expect(
    tester.getTopLeft(_original(scrolled)).dx,
    closeTo(tester.getTopLeft(_translation(scrolled)).dx, 1),
  );
  expect(
    tester.getTopLeft(_original(scrolled)).dy,
    greaterThan(tester.getTopLeft(_translation(scrolled)).dy),
  );
  expect(tester.takeException(), isNull);

  await tester.drag(list, const Offset(0, 150));
  await tester.pumpAndSettle();
  final earlier = _currentParagraph(tester);
  expect(earlier, lessThan(scrolled));
  tester.view.physicalSize = const Size(760, 360);
  await tester.pumpAndSettle();
  expect(_currentParagraph(tester), earlier);
  expect(tester.takeException(), isNull);
}

Future<void> _goto(WidgetTester tester, int number) async {
  await tester.tap(_paragraphNumber());
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).last, '$number');
  await tester.tap(find.text('前往段落'));
  await tester.pumpAndSettle();
}

Future<void> _bookmarks(WidgetTester tester) async {
  final fixture = _TranslationDialogFixture();
  await fixture.open(tester, initial: 0);
  await _goto(tester, 65);
  expect(_currentParagraph(tester), 64);
  expect(find.byType(BookBilingualParagraph).evaluate().length, lessThan(22));
  await tester.tap(find.byTooltip('保存本段书签'));
  await tester.pumpAndSettle();
  final saved = fixture.translation.blocks[64];
  expect(fixture.saved, (start: saved.start, end: saved.end));
  expect(find.text('已保存本段书签'), findsOneWidget);
  await _goto(tester, 3);
  expect(_currentParagraph(tester), 2);
  await tester.tap(_paragraphNumber());
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, '旧城书签🙂'));
  await tester.pumpAndSettle();
  expect(_currentParagraph(tester), 64);
  await tester.tap(find.text('返回原文'));
  await tester.pumpAndSettle();
  expect(fixture.result?.sourceOffset, saved.start);
}

Future<void> _revokePicker(WidgetTester tester) async {
  final fixture = _TranslationDialogFixture();
  await fixture.open(tester, initial: 0);
  await tester.tap(find.byTooltip('保存本段书签'));
  await tester.pumpAndSettle();
  await tester.tap(_paragraphNumber());
  await tester.pumpAndSettle();
  expect(find.widgetWithText(ListTile, '旧城书签🙂'), findsOneWidget);
  fixture.access.value = false;
  await tester.pumpAndSettle();
  expect(find.text('当前规则限制访问'), findsWidgets);
  expect(find.widgetWithText(ListTile, '旧城书签🙂'), findsNothing);
  expect(
    tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '前往段落'))
        .onPressed,
    isNull,
  );
  expect(fixture.result, isNull);
}

Future<void> _unavailableBookmarks(WidgetTester tester) async {
  final fixture = _TranslationDialogFixture()..bookmarksUnavailable = true;
  await fixture.open(tester, initial: 0);
  await tester.tap(_paragraphNumber());
  await tester.pumpAndSettle();
  expect(find.text('暂时无法读取书签'), findsOneWidget);
  await tester.enterText(find.byType(TextField).last, '15');
  await tester.tap(find.text('前往段落'));
  await tester.pumpAndSettle();
  expect(_currentParagraph(tester), 14);
}

final class _TranslationDialogFixture {
  _TranslationDialogFixture() {
    final text = StringBuffer();
    final blocks = <AdoptedTranslationBlock>[];
    for (var index = 0; index < 70; index++) {
      final start = text.length;
      text.write(original(index));
      blocks.add((start: start, end: text.length, text: translated(index)));
      text.write('\n\n');
    }
    body = text.toString();
    translation = AdoptedChapterTranslation(
      '英语',
      versionTextDigest(body),
      blocks,
    );
  }

  late final String body;
  late final AdoptedChapterTranslation translation;
  final access = ValueNotifier(true);
  var bookmarksUnavailable = false;
  ReadingRange? saved;
  AdoptedTranslationExit? result;

  static String original(int index) =>
      '原文第 $index 段🙂。 ${'灯照亮河边。' * (5 + index % 4)}';
  static String translated(int index) =>
      'Paragraph $index · ${'The lamp lit the river. ' * (3 + index % 6)}';

  Future<void> open(WidgetTester tester, {required int initial}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1120, 780);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(access.dispose);
    final revision = (number: 1, proofread: false, value: translation);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await showAdoptedChapterTranslations(
                  context,
                  translations: [revision],
                  body: body,
                  accessChanges: access,
                  allowed: () => access.value,
                  correct: (_, _, _) async => revision,
                  history: (_, _) async => [(number: 1, proofread: false)],
                  readRevision: (_, _, _) async => revision,
                  navigation: (
                    initialOffset: translation.blocks[initial].start,
                    loadBookmarks: () async {
                      if (bookmarksUnavailable) {
                        throw const FormatException('Fixture record');
                      }
                      return [
                        if (saved case final range?)
                          (offset: range.start, excerpt: '旧城书签🙂'),
                      ];
                    },
                    saveBookmark: (range) async => saved = range,
                  ),
                );
              },
              child: const Text('打开双语译文'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开双语译文'));
    await tester.pumpAndSettle();
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_question_search.dart';
import 'package:zero_player/features/books/domain/book_question_answer.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/books/presentation/book_question_search_page.dart';

void main() {
  testWidgets('narrow search cancels stale scopes and reviews a selected hit', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 560);
    tester.view.viewInsets = const FakeViewPadding(bottom: 190);
    addTearDown(tester.view.reset);
    final access = ValueNotifier(true);
    addTearDown(access.dispose);
    final oldSearch = Completer<BookQuestionSearchResult>();
    final scopes = <int>[];
    CancellationToken? oldToken;
    BookQuestionScope? selected;
    await tester.pumpWidget(
      _host((context) async {
        selected = await chooseBookQuestionSearch(
          context,
          chapterCount: 10000,
          allowed: () => access.value,
          changes: access,
          scan: (search, through, token, progress) {
            scopes.add(through);
            if (through == 20) {
              oldToken = token;
              return oldSearch.future;
            }
            return search.scan(
              [10000],
              (_) async => _lateDocument(),
              token,
              progress,
            );
          },
        );
      }),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    await _enter(tester, '最后读完的章号', '20');
    await _enter(tester, '检索关键词', '铜铃');
    expect(tester.takeException(), isNull);
    tester.view.resetViewInsets();
    await _tap(tester, '检索离线正文');
    expect(oldToken, isNotNull);
    await _tap(tester, '整本离线');
    expect(oldToken!.isCancelled, isTrue);
    oldSearch.complete((
      hits: <BookQuestionSearchHit>[],
      eligible: 20,
      readable: 20,
      matched: 0,
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('20 /'), findsNothing);
    await _tap(tester, '检索离线正文');
    await tester.pumpAndSettle();
    expect(scopes, [20, 10000]);
    const label = '第 10000 章 · 样本末章';
    await tester.scrollUntilVisible(
      find.text(label),
      60,
      scrollable: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable && widget.axisDirection == AxisDirection.down,
      ),
    );
    await _tap(tester, label);
    await _tap(tester, '核对问答范围（已选 1 章）');
    await tester.pumpAndSettle();
    expect(selected?.retrieval, (through: 10000, entireBook: true));
    expect(selected?.sources.single.anchor.quote, '听见铜铃🙂。');
    expect(tester.takeException(), isNull);
  });
}

Widget _host(Future<void> Function(BuildContext) open) => MaterialApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: const TextScaler.linear(2)),
    child: child!,
  ),
  home: Builder(
    builder: (context) => Scaffold(
      body: TextButton(onPressed: () => open(context), child: const Text('打开')),
    ),
  ),
);

Future<void> _enter(WidgetTester tester, String label, String value) async {
  final field = find.widgetWithText(TextField, label);
  await tester.ensureVisible(field);
  await tester.enterText(field, value);
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pump();
  await tester.tap(target.hitTestable());
  await tester.pump();
}

BookQuestionSearchDocument _lateDocument() {
  const body = '听见铜铃🙂。';
  final version = VersionChapter(
    baseId: 'book',
    chapterId: 'last',
    revision: 'edition',
    displayPolicyVersion: 'display',
    paragraphs: [VersionParagraph('last', body)],
  );
  return (
    title: '样本末章',
    body: body,
    visibleFrom: 0,
    anchor: (start, end) => version.anchor('last', start, end),
  );
}

part of 'phase_two_local_excerpt_test.dart';

Future<void> verifyMyMemoryShortSelection(WidgetTester tester) async {
  const result = 'The fleet came into view.';
  final endpoint = BookMyMemoryRequest.destination.replace(
    queryParameters: {'q': _modelQuote, 'langpair': 'zh-CN|en'},
  );
  final http = _myMemoryHttpFixture(endpoint, result);
  final diagnostics = <Map<String, Object?>>[];
  await traceRequests(
    diagnostics,
    () => http.run(
      () => _withOfflineReader(
        tester,
        _modelPassage,
        (services) async {
          await _openSecondQuoteExcerpt(tester);
          await _tap(tester, find.text('短选区翻译'));
          await _reviewMyMemorySelection(tester);
          expect(http.opened, isEmpty);
          await _tap(tester, find.text('同意此用途'));
          final send = find.widgetWithText(FilledButton, '确认发送选区');
          await _until(tester, () => send.hitTestable().evaluate().length == 1);
          final grant = services.externalSharingPolicy.consents.single;
          expect(
            grant.origin,
            HeaderPolicy.origin(BookMyMemoryRequest.destination),
          );
          expect(grant.purpose, ExternalSharingPurpose.translation);
          expect(http.opened, isEmpty);

          await _tap(tester, send);
          await _until(
            tester,
            () => find.text('MyMemory 暂时无法翻译此选区').evaluate().length == 1,
          );
          expect(http.opened, [endpoint]);
          await _tap(tester, send);
          await _until(
            tester,
            () =>
                find.widgetWithText(SelectableText, result).evaluate().length ==
                1,
          );
          expect(http.opened, [endpoint, endpoint]);
          for (final call in http.sent) {
            expect(call.followsRedirects, isFalse);
            expect(call.bytes, isEmpty);
            expect(call.headers['authorization'], isNull);
          }
          await services.externalSharingPolicy.setConsent(grant, false);
          await _until(
            tester,
            () => find.text('同意此用途').hitTestable().evaluate().length == 1,
          );
          expect(find.widgetWithText(SelectableText, result), findsNothing);
          expect(send, findsNothing);
          await _tap(tester, find.text('同意此用途'));
          await _tap(tester, send);
          await _until(
            tester,
            () => find.text('MyMemory 今日选区翻译额度已用完').evaluate().length == 1,
          );
          expect(http.opened, [endpoint, endpoint]);
          debugPrintSynchronously(
            'ZP_MYMEMORY_SELECTION_VERIFIED exact=true confirmed=true redirectBlocked=true revoked=true quota=true requests=2',
          );
        },
        setup: (services) async {
          if (Platform.isAndroid) {
            await services.books.store.write(
              readerPreferencesKey,
              const ReaderPreferences(immersive: false).toJson(),
            );
          }
          final today = DateTime.now().toUtc().toIso8601String().substring(
            0,
            10,
          );
          final before =
              BookMyMemoryRequest.anonymousDailyCharacters -
              2 * _modelQuote.runes.length;
          await services.books.store.write(
            'books_assistant_budget:mymemory-short-selection:$today',
            {'requests': 0, 'characters': before},
          );
        },
        modelRequests: 2,
      ),
    ),
  );
  expect(
    diagnostics.where(
      (entry) => Uri.tryParse('${entry['url']}')?.host == endpoint.host,
    ),
    isEmpty,
  );
}

ModelHttpFixture _myMemoryHttpFixture(Uri endpoint, String result) {
  var attempts = 0;
  return ModelHttpFixture(endpoint, (_) {
    if (++attempts == 1) {
      return (
        status: 307,
        headers: {'location': 'https://other.example/translate'},
        body: const Stream.empty(),
      );
    }
    return (
      status: 200,
      headers: {'content-type': 'application/json'},
      body: Stream.value(
        utf8.encode(
          jsonEncode({
            'responseStatus': 200,
            'responseData': {'translatedText': result},
          }),
        ),
      ),
    );
  }, expectedMethod: 'GET');
}

Future<void> _reviewMyMemorySelection(WidgetTester tester) async {
  expect(find.text(BookMyMemoryRequest.destination.toString()), findsOneWidget);
  expect(find.textContaining('长期保存提交的选区'), findsOneWidget);
  expect(
    find.widgetWithText(SelectableText, _modelQuote).hitTestable(),
    findsOneWidget,
  );
  expect(find.text('确认发送选区'), findsNothing);
  for (final (label, code) in [('原文语言代码', 'zh-CN'), ('目标语言代码', 'en')]) {
    final field = find.widgetWithText(TextField, label);
    await tester.ensureVisible(field);
    await tester.enterText(field, code);
  }
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
}

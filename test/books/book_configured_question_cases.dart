part of 'book_configured_assistant_test.dart';

const _fixtureQuestion = '舟队是第几次出现？';

Future<void> _citedQuestionHistory() async {
  final f = await _Fixture.start();
  final target = await f.grant(ModelScene.question);
  final attempts = <String>[];
  final replies = BookConfiguredAssistant(
    completeLocally: (request, _, token) async {
      token.check();
      attempts.add(request.jsonBody);
      return chatCompletionFixture(_questionReply());
    },
  );
  final scope = await _openQuestion(f, replies);
  final token = CancellationToken();
  final first = await scope.preview(_fixtureQuestion, token);
  expect(_questionWire(first)['history'], isNull);
  expect(_questionWire(first)['sourceText'], _Fixture.quote);
  expect(attempts, isEmpty);
  final reply = await scope.execute(first, token);
  final turn = (
    question: first.input,
    answer: scope.questionAnswer(reply.result.text),
  );
  expect(() => scope.questionTurn([turn, turn, turn]), throwsFormatException);
  final plain = await scope.preview(_fixtureQuestion, token);
  expect(plain.requests, 0);
  await scope.execute(plain, token);
  expect(attempts, [first.request.jsonBody]);

  final follow = scope.questionTurn([turn]);
  final reviewed = await follow.preview(_fixtureQuestion, token);
  expect(reviewed.requests, 1);
  expect(_questionWire(reviewed)['history'], [
    {
      'question': _fixtureQuestion,
      'claims': [
        {'kind': 'source', 'text': '原文提到船队。'},
        {'kind': 'insufficient', 'text': '船队的去向无从核对。'},
      ],
    },
  ]);
  expect(reviewed.request.jsonBody, isNot(first.request.jsonBody));
  expect(attempts, [first.request.jsonBody]);
  await expectLater(scope.execute(reviewed, token), throwsFormatException);
  await follow.execute(reviewed, token);
  expect(attempts, [first.request.jsonBody, reviewed.request.jsonBody]);
  expect((await follow.preview(_fixtureQuestion, token)).requests, 0);

  await f.policy.setConsent(target, false);
  expect(() => scope.checkQuestionExchange(turn), throwsFormatException);
  await expectLater(
    follow.preview(_fixtureQuestion, token),
    throwsFormatException,
  );
  expect(attempts.length, 2);
}

Future<void> _unresolvedQuestionReply() async {
  final f = await _Fixture.start();
  await f.grant(ModelScene.question);
  var calls = 0;
  final replies = BookConfiguredAssistant(
    completeLocally: (_, _, token) async {
      token.check();
      calls++;
      return chatCompletionFixture(_questionReply(quote: _Fixture.passage));
    },
  );
  final scope = await _openQuestion(f, replies);
  final token = CancellationToken();
  final request = await scope.preview(_fixtureQuestion, token);
  await expectLater(
    scope.execute(request, token),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('出处无法核对'),
      ),
    ),
  );
  expect(
    (await scope.preview(_fixtureQuestion, token)).state,
    BookConfiguredRequestState.pending,
  );
  expect(calls, 1);
}

Future<void> _crossChapterQuestionVersions() async {
  final fixture = await _Fixture.start();
  final target = await fixture.grant(ModelScene.question);
  VersionAnchor second(String body) => VersionChapter(
    baseId: fixture.selection.baseId,
    chapterId: 'second',
    revision: 'source',
    displayPolicyVersion: 'default',
    paragraphs: [VersionParagraph('p', body)],
  ).anchor('p', 0, body.length);
  final oldChapter = second(_Fixture.passage);
  var currentSecond = oldChapter;
  final sent = <String>[];
  final assistant = BookConfiguredAssistant(
    completeLocally: (request, _, token) async {
      token.check();
      sent.add(request.jsonBody);
      return chatCompletionFixture(
        citedQuestionFixture([
          {
            'kind': 'source',
            'text': '第三章有船队。',
            'chapter': 3,
            'quote': _Fixture.quote,
            'occurrence': 2,
          },
        ]),
      );
    },
  );

  Future<BookConfiguredSelection> open(VersionAnchor chapter) async {
    final authorization = BookModelAuthorization.question(
      defaults: fixture.bindings,
      policy: fixture.policy,
      store: fixture.store,
      book: fixture.book,
      scope: BookQuestionScope([
        (number: 1, title: '桥上', anchor: fixture.selection, excerpt: false),
        (number: 3, title: '港口', anchor: chapter, excerpt: false),
      ]),
      checkScope: () {},
      validateSource: (source) async =>
          source.number == 3 ? currentSecond : fixture.selection,
    );
    return assistant.open(
      authorization,
      await authorization.inspect(ModelScene.question),
      (_) {},
      questionHistory: const [],
    );
  }

  final first = await open(oldChapter);
  final token = CancellationToken();
  final preview = await first.preview(_fixtureQuestion, token);
  final wire = _questionWire(preview);
  expect(wire['sourceText'], isNull);
  expect((wire['sources'] as List).map((row) => row['chapter']), [1, 3]);
  expect(sent, isEmpty);
  final reply = await first.execute(preview, token);
  final answer = first.questionAnswer(reply.result.text);
  expect(answer.claims.single.citation!.chapterId, oldChapter.chapterId);
  final cached = await first.preview(_fixtureQuestion, token);
  expect(cached.requests, 0);
  await first.execute(cached, token);
  currentSecond = second('新文本：${_Fixture.passage}');
  await expectLater(first.execute(cached, token), throwsFormatException);
  final changed = await open(currentSecond);
  final replacement = await changed.preview(_fixtureQuestion, token);
  expect(replacement.requests, 1);
  expect(replacement.request.jsonBody, isNot(preview.request.jsonBody));
  expect(
    () => changed.checkQuestionExchange((
      question: _fixtureQuestion,
      answer: answer,
    )),
    throwsFormatException,
  );
  expect(sent, [preview.request.jsonBody]);
  await fixture.policy.setConsent(target, false);
  await expectLater(changed.execute(replacement, token), throwsFormatException);
  expect(sent, hasLength(1));
}

Future<BookConfiguredSelection> _openQuestion(
  _Fixture fixture,
  BookConfiguredAssistant assistant,
) async => assistant.open(
  fixture.authorization,
  await fixture.authorization.inspect(ModelScene.question),
  (_) {},
  questionHistory: const [],
);

Map _questionWire(BookConfiguredRequestPreview draft) {
  final body = jsonDecode(draft.request.jsonBody) as Map;
  final message = (body['messages'] as List).last['content'] as String;
  return jsonDecode(
        message
            .split('\n')
            .singleWhere((line) => line.startsWith('{"question":')),
      )
      as Map;
}

String _questionReply({String quote = _Fixture.quote}) => citedQuestionFixture([
  {'kind': 'source', 'text': '原文提到船队。', 'quote': quote, 'occurrence': 1},
  {'kind': 'insufficient', 'text': '船队的去向无从核对。'},
]);

part of 'book_configured_chapter_translation_test.dart';

typedef _SavedAdoptionFixture = ({
  _Fixture fixture,
  BookConfiguredWholeTranslation whole,
  BookModelPreflight plan,
  BookTranslationTask task,
  SavedTranslatedChapter viewed,
  List<String> sent,
});

Future<_SavedAdoptionFixture> _prepareSavedAdoption() async {
  final sent = <String>[];
  final fixture = await _Fixture.open(
    await _temporaryLibrary(),
    BookConfiguredAssistant(
      completeLocally: (request, id, token) async {
        token.check();
        sent.add(id);
        return chatCompletionFixture(
          request.jsonBody.contains(_middleText)
              ? 'The fleet reached port.'
              : 'Translated first chapter.',
        );
      },
    ),
  );
  final whole = await _installWholeCatalog(fixture);
  final plan = await fixture.grant();
  await fixture.scope.setLimits(
    plan,
    const BookAssistantBudget(requests: 4),
    CancellationToken(),
  );
  final draft = await whole.preview(
    plan,
    _target,
    CancellationToken(),
    dependencies: _chain,
  );
  expect(await _runReviewFixture(whole, draft), isFalse);
  final task = (await fixture.saved()).single;
  expect(task.completedChapters, 2);
  final viewed = await whole.readChapter(plan, task, 1, CancellationToken());
  expect(viewed.progress.chapter, _middle);
  expect(viewed.blocks.single.original.quote, _middleText);
  expect(sent, hasLength(4));
  return (
    fixture: fixture,
    whole: whole,
    plan: plan,
    task: task,
    viewed: viewed,
    sent: sent,
  );
}

Future<void> _adoptSavedWholeChapter() async {
  final (:fixture, :whole, :plan, :task, :viewed, :sent) =
      await _prepareSavedAdoption();
  final adopted = BookAdoptedTranslations(fixture.books);
  final usage = await fixture.scope.usage(plan);
  final body = (await whole.adoptChapter(
    plan,
    viewed,
    CancellationToken(),
  )).body;
  expect(body, _middleText);
  final first = (await adopted.currentVersions(
    _book,
    _middle,
    body,
    () {},
  )).single;
  expect(first.value.blocks.single, (
    start: 0,
    end: _middleText.length,
    text: 'The fleet reached port.',
  ));
  expect(
    await adopted.load(_book, _chapter, fixture.source.body, () {}),
    isEmpty,
  );
  expect(await adopted.load(_book, _last, _lastText, () {}), isEmpty);
  final proofread = await adopted.correct(
    book: _book,
    chapter: _middle,
    body: body,
    expected: first,
    changes: const {0: 'The fleet entered the harbour.'},
    check: () {},
  );
  final reopened = await whole.readChapter(plan, task, 1, CancellationToken());
  await whole.adoptChapter(plan, reopened, CancellationToken());
  final current = (await adopted.currentVersions(
    _book,
    _middle,
    body,
    () {},
  )).single;
  expect(current.number, 2);
  expect(current.value.digest, proofread.value.digest);
  final after = await fixture.scope.usage(plan);
  expect(
    (after.requests, after.characters),
    (usage.requests, usage.characters),
  );
  expect((await fixture.saved()).single.toJson(), task.toJson());
  expect(sent, hasLength(4));
}

Future<void> _guardSavedWholeAdoption() async {
  final (:fixture, :whole, :plan, viewed: viewed, task: _, :sent) =
      await _prepareSavedAdoption();
  final store = fixture.books.store;
  final adopted = BookAdoptedTranslations(fixture.books);
  Future<void> adopt() => whole.adoptChapter(plan, viewed, CancellationToken());
  final taskKey = BookTranslationTasks.storageKey(_book);
  final checkpoint = await store.readBookValue(_book, taskKey);
  await store.writeBookValue(_book, taskKey, null);
  await expectLater(adopt(), throwsFormatException);
  await store.writeBookValue(_book, taskKey, checkpoint);

  final cacheKey = 'books_assistant:${_book.id}:${sent.last}';
  final cached = await store.readBookValue(_book, cacheKey) as Map;
  await store.writeBookValue(_book, cacheKey, {
    ...cached,
    'result': 'Changed reply.',
  });
  await expectLater(adopt(), throwsFormatException);
  await store.writeBookValue(_book, cacheKey, cached);

  final caller = CancellationToken();
  await expectLater(
    store.db.transaction(() async {
      await whole.adoptChapter(plan, viewed, caller);
      caller.cancel();
    }),
    throwsA(isA<RequestCancelled>()),
  );
  expect(await adopted.load(_book, _middle, _middleText, () {}), isEmpty);

  await fixture.app.externalSharingPolicy.setConsent(plan.target!, false);
  await expectLater(adopt(), throwsFormatException);
  final approved = await fixture.grant();
  await _saveWholeChapter(fixture, _middle, '显示已变。🙂');
  await expectLater(
    whole.adoptChapter(approved, viewed, CancellationToken()),
    throwsFormatException,
  );
  expect(await adopted.load(_book, _middle, _middleText, () {}), isEmpty);
  expect(await adopted.load(_book, _middle, '显示已变。🙂', () {}), isEmpty);
  expect(sent, hasLength(4));
}

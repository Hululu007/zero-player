part of 'book_configured_chapter_translation_test.dart';

BookTranslationDependencies get _chain => BookTranslationDependencies({
  _middle.id: [_chapter.id],
  _last.id: [_middle.id],
});

Future<void> _dependentChaptersResume() async {
  final root = await _temporaryLibrary();
  final sent = <String>[];
  final progress = <BookTranslationProgress>[];
  final entered = Completer<void>();
  final release = Completer<void>();
  final assistant = BookConfiguredAssistant(
    completeLocally: (request, _, token) async {
      final prompt = request.jsonBody;
      sent.add(prompt);
      if (sent.length == 1) {
        entered.complete();
        await release.future;
      }
      if (prompt.contains(_middleText) && !prompt.contains(_lastText)) {
        expect(progress.where((item) => item.chapterIndex == 0), hasLength(3));
      }
      token.check();
      return chatCompletionFixture('The fleet reached port.');
    },
  );
  final fixture = await _Fixture.open(root, assistant);
  try {
    await fixture.saveRecipe('沿用第一版提示词', 'fleet');
    final whole = await _installWholeCatalog(fixture);
    await _saveWholeChapter(fixture, _last, '船队$_lastText');
    final plan = await fixture.grant();
    await fixture.scope.setLimits(
      plan,
      const BookAssistantBudget(requests: 4),
      CancellationToken(),
    );
    final independent = await whole.preview(plan, _target, CancellationToken());
    final independentWindowCharacters = independent.requestsForReview.fold(
      0,
      (sum, item) => sum + item.draft.request.characters,
    );
    await fixture.scope.setLimits(
      plan,
      BookAssistantBudget(requests: 4, characters: independentWindowCharacters),
      CancellationToken(),
    );
    final limited = await whole.preview(
      plan,
      _target,
      CancellationToken(),
      dependencies: _chain,
    );
    expect(limited.requestsForReview, hasLength(3));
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
    expect(draft.remaining.requests, independent.remaining.requests);
    expect(
      draft.remaining.characters,
      greaterThan(independent.remaining.characters),
    );
    final middle = draft.requestsForReview.last.draft;
    expect(middle.contextChapters, [_chapter.title]);
    expect(middle.request.jsonBody, contains('港口的船队。'));
    expect(middle.request.jsonBody, isNot(contains(_lastText)));
    expect(sent, isEmpty);
    expect(await fixture.saved(), isEmpty);
    final result = whole.run(
      draft,
      CancellationToken(),
      canDispatch: () async => true,
      report: progress.add,
      started: (_) {},
    );
    await entered.future.timeout(const Duration(seconds: 6));
    expect(sent, hasLength(1));
    release.complete();
    expect(await result, isFalse);
    expect(
      sent,
      draft.requestsForReview.map((item) => item.draft.request.jsonBody),
    );
    final saved = (await fixture.saved()).single;
    expect(saved.completedChapters, 2);
    expect(saved.dependencies.toJson(), _chain.toJson());
    await fixture.close();
    await _continueDependentTask(root, assistant, saved, sent);
  } finally {
    if (!release.isCompleted) release.complete();
  }
}

Future<void> _continueDependentTask(
  Directory root,
  BookConfiguredAssistant assistant,
  BookTranslationTask checkpoint,
  List<String> sent,
) async {
  final fixture = await _Fixture.open(root, assistant, existing: true);
  final saved = (await fixture.saved()).single;
  expect(saved.id, checkpoint.id);
  expect(saved.dependencies.toJson(), _chain.toJson());
  await fixture.saveRecipe('新的提示词', 'updated fleet');
  final plan = await fixture.scope.authorization.inspect(
    ModelScene.translation,
  );
  await fixture.scope.setLimits(
    plan,
    const BookAssistantBudget(requests: 5),
    CancellationToken(),
  );
  final whole = BookConfiguredWholeTranslation(fixture.scope, _catalog);
  await expectLater(
    whole.preview(
      plan,
      _target,
      CancellationToken(),
      previous: saved,
      dependencies: BookTranslationDependencies.empty,
    ),
    throwsFormatException,
  );
  final draft = await whole.preview(
    plan,
    _target,
    CancellationToken(),
    previous: saved,
  );
  final reviewed = draft.requestsForReview.single.draft;
  expect(reviewed.contextChapters, [_middle.title]);
  expect(
    reviewed.request.jsonBody,
    contains(_middleText.substring(0, _middleText.indexOf('🙂'))),
  );
  expect(reviewed.request.jsonBody, contains(_lastText));
  expect(reviewed.request.jsonBody, contains('沿用第一版提示词'));
  expect(reviewed.request.jsonBody, isNot(contains('新的提示词')));
  expect(reviewed.request.jsonBody, contains('船队 → fleet'));
  expect(reviewed.request.jsonBody, isNot(contains('updated fleet')));
  final progress = <int>[];
  expect(
    await whole.run(
      draft,
      CancellationToken(),
      canDispatch: () async => true,
      report: (item) => progress.add(item.chapterIndex),
      started: (_) {},
    ),
    isTrue,
  );
  expect(progress, [2]);
  expect(sent, hasLength(5));
  expect(sent.last, reviewed.request.jsonBody);
  final completed = (await fixture.saved()).single;
  expect(completed.id, saved.id);
  expect(completed.completed, isTrue);
  final cached = await whole.readChapter(
    plan,
    completed,
    2,
    CancellationToken(),
  );
  expect(cached.blocks.single.translated, 'The fleet reached port.');
  expect(sent, hasLength(5));
  await fixture.app.externalSharingPolicy.setConsent(plan.target!, false);
  await expectLater(
    whole.readChapter(plan, completed, 2, CancellationToken()),
    throwsFormatException,
  );
  expect(sent, hasLength(5));
}

Future<void> _changedTranslationPredecessor() async {
  final root = await _temporaryLibrary();
  final lastEntered = Completer<void>();
  final release = Completer<String>();
  var sent = 0;
  final fixture = await _Fixture.open(
    root,
    BookConfiguredAssistant(
      completeLocally: (request, _, token) {
        token.check();
        sent++;
        if (request.jsonBody.contains(_lastText)) {
          lastEntered.complete();
          return release.future;
        }
        return Future.value(chatCompletionFixture('Completed chapter.'));
      },
    ),
  );
  try {
    final whole = await _installWholeCatalog(fixture);
    final plan = await fixture.grant();
    await expectLater(
      whole.preview(
        plan,
        _target,
        CancellationToken(),
        dependencies: BookTranslationDependencies({
          _chapter.id: [_middle.id],
        }),
      ),
      throwsFormatException,
    );
    expect(sent, 0);
    final draft = await whole.preview(
      plan,
      _target,
      CancellationToken(),
      dependencies: _chain,
    );
    final result = expectLater(
      whole.run(
        draft,
        CancellationToken(),
        canDispatch: () async => true,
        report: (_) {},
        started: (_) {},
      ),
      throwsFormatException,
    );
    await lastEntered.future.timeout(const Duration(seconds: 6));
    await _saveWholeChapter(fixture, _middle, '船队随后更名。');
    release.complete(chatCompletionFixture('A stale dependent reply.'));
    await result;
    final saved = (await fixture.saved()).single;
    expect(saved.completedChapters, 2);
    expect(saved.completed, isFalse);
    await expectLater(
      whole.preview(plan, _target, CancellationToken(), previous: saved),
      throwsFormatException,
    );
    expect(sent, 5);
  } finally {
    if (!release.isCompleted) {
      release.complete(chatCompletionFixture('Unused.'));
    }
  }
}

Future<void> _largeTranslationDependencyPlan() async {
  final root = await _temporaryLibrary();
  final sent = <String>[];
  final fixture = await _Fixture.open(
    root,
    BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        sent.add(request.jsonBody);
        return chatCompletionFixture('Reviewed segment.');
      },
    ),
  );
  final catalog = [
    _chapter,
    for (var index = 2; index <= 100; index++)
      BookChapter('样本第$index章', _origin.endpoint.resolve('/samples/$index')),
  ];
  await fixture.books.store.saveBook(_book, chapters: catalog, favorite: true);
  for (final (index, chapter) in catalog.indexed.skip(1)) {
    await _saveWholeChapter(
      fixture,
      chapter,
      '第${index + 1}章，李船长通知船队。\n\n'
      'Captain Li: “Do not unload ${index + 10} crates.” count(${index + 10}).',
    );
  }
  final links = BookTranslationDependencies({
    for (var index = 1; index < catalog.length; index++)
      if (index == 1 || index % 5 == 0)
        catalog[index].id: [catalog[index - 1].id],
  });
  final plan = await fixture.grant();
  await fixture.scope.setLimits(
    plan,
    const BookAssistantBudget(requests: 4, characters: 10000),
    CancellationToken(),
  );
  final whole = BookConfiguredWholeTranslation(fixture.scope, catalog);
  final preparing = Stopwatch()..start();
  final draft = await whole.preview(
    plan,
    _target,
    CancellationToken(),
    dependencies: links,
  );
  preparing.stop();
  final reviewed = draft.requestsForReview
      .map((item) => item.draft.request)
      .toList(growable: false);
  expect(draft.chapterCount, 100);
  expect(draft.remaining.requests, 201);
  expect(reviewed, hasLength(4));
  expect(reviewed.last.jsonBody, contains('前章摘要'));
  final characters = reviewed.fold(
    0,
    (sum, request) => sum + request.characters,
  );
  expect(characters, lessThanOrEqualTo(10000));
  expect(sent, isEmpty);
  final executing = Stopwatch()..start();
  expect(
    await whole.run(
      draft,
      CancellationToken(),
      canDispatch: () async => true,
      report: (_) {},
      started: (_) {},
    ),
    isFalse,
  );
  executing.stop();
  expect(sent, reviewed.map((request) => request.jsonBody));
  final task = (await fixture.saved()).single;
  final reviewing = Stopwatch()..start();
  final verdict = await whole.reviewTerminology(
    plan,
    task,
    CancellationToken(),
  );
  reviewing.stop();
  expect(
    (verdict.chapters, verdict.totalChapters, verdict.blocks),
    (1, 100, 3),
  );
  expect(verdict.terms, 0);
  expect(verdict.findings, isEmpty);
  expect(sent, hasLength(4));
  stdout.writeln(
    '100 chapters, ${links.chapters.length} dependencies, '
    '${draft.remaining.requests} segments, ${reviewed.length} requests and $characters reviewed characters. '
    'Preview ${preparing.elapsedMilliseconds} ms, '
    'bounded run ${executing.elapsedMilliseconds} ms, '
    'completed prefix review ${reviewing.elapsedMilliseconds} ms.',
  );
}

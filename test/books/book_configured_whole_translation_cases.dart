part of 'book_configured_chapter_translation_test.dart';

final _middle = BookChapter('第二章', _origin.endpoint.resolve('/middle'));
final _last = BookChapter('第三章', _origin.endpoint.resolve('/last'));
final _catalog = [_chapter, _middle, _last];
const _middleText = '午后船队进港。🙂';
const _lastText = '最后一艘船靠岸。';

Future<void> _wholeBudget() async {
  final root = await _temporaryLibrary();
  final sent = <String>[];
  final first = Completer<void>();
  final secondChapter = Completer<void>();
  final release = Completer<void>();
  final assistant = BookConfiguredAssistant(
    completeLocally: (request, _, token) async {
      final text = request.jsonBody;
      sent.add(text);
      if (text.contains('港口的船队。🙂')) {
        first.complete();
        await release.future;
      } else if (text.contains(_middleText)) {
        secondChapter.complete();
      }
      token.check();
      return chatCompletionFixture(
        text.contains(_middleText) ? 'Second chapter.' : 'Aligned text.',
      );
    },
  );
  final fixture = await _Fixture.open(root, assistant);
  try {
    final whole = await _installWholeCatalog(fixture);
    final plan = await fixture.grant();
    await fixture.scope.setLimits(
      plan,
      const BookAssistantBudget(requests: 4),
      CancellationToken(),
    );
    final draft = await whole.preview(plan, _target, CancellationToken());
    expect(draft.chapterCount, 3);
    expect(draft.total, 5);
    expect(draft.remaining.requests, 5);
    expect(draft.requestsForReview.map((item) => item.chapter.id), [
      _chapter.id,
      _chapter.id,
      _chapter.id,
      _middle.id,
    ]);
    expect(draft.approvedBlocks, 4);
    expect(sent, isEmpty);

    final progress = <BookTranslationProgress>[];
    final running = whole.run(
      draft,
      CancellationToken(),
      canDispatch: () async => true,
      report: progress.add,
      started: (_) {},
    );
    await Future.wait([
      first.future,
      secondChapter.future,
    ]).timeout(const Duration(seconds: 6));
    expect(sent, hasLength(2));
    expect(progress, isEmpty);
    release.complete();
    expect(await running, isFalse);
    expect(progress.map((item) => item.chapterIndex), [0, 0, 0, 1]);
    expect(
      sent.toSet(),
      draft.requestsForReview
          .map((item) => item.draft.request.jsonBody)
          .toSet(),
    );
    final saved = (await fixture.saved()).single;
    expect(saved.configured && saved.whole, isTrue);
    expect(saved.completedChapters, 2);
    expect(saved.completed, isFalse);
    await _resumeWholeBudget(root, fixture, assistant, sent);
  } finally {
    if (!release.isCompleted) release.complete();
  }
}

Future<void> _resumeWholeBudget(
  Directory root,
  _Fixture initial,
  BookConfiguredAssistant assistant,
  List<String> sent,
) async {
  final saved = (await initial.saved()).single;
  await initial.close();
  final fixture = await _Fixture.open(root, assistant, existing: true);
  final plan = await fixture.scope.authorization.inspect(
    ModelScene.translation,
  );
  await fixture.saveRecipe('重新打开后设置的提示词', 'updated fleet');
  await fixture.scope.setLimits(
    plan,
    const BookAssistantBudget(requests: 5),
    CancellationToken(),
  );
  final whole = BookConfiguredWholeTranslation(fixture.scope, _catalog);
  final draft = await whole.preview(
    plan,
    _target,
    CancellationToken(),
    previous: saved,
  );
  expect(draft.remaining.requests, 1);
  expect(draft.requestsForReview.single.chapter, _last);
  expect(
    draft.requestsForReview.single.draft.request.jsonBody,
    isNot(contains('重新打开后设置的提示词')),
  );
  final chapters = <int>[];
  expect(
    await whole.run(
      draft,
      CancellationToken(),
      canDispatch: () async => true,
      report: (item) => chapters.add(item.chapterIndex),
      started: (_) {},
    ),
    isTrue,
  );
  expect(chapters, [2]);
  expect(sent, hasLength(5));
  final completed = (await fixture.saved()).single;
  expect(completed.id, saved.id);
  expect(completed.completed, isTrue);
  final previous = await whole.readChapter(
    plan,
    completed,
    0,
    CancellationToken(),
  );
  expect(previous.progress.chapter, _chapter);
  expect(previous.blocks.map((block) => block.original.quote), [
    '港口的船队。🙂',
    '守卫望向船队。🙂',
    '船队进入海湾。',
  ]);
  expect(sent, hasLength(5));
}

Future<void> _wholeScopeChanges() async {
  final root = await _temporaryLibrary();
  final entered = Completer<void>();
  final reply = Completer<String>();
  var calls = 0;
  final fixture = await _Fixture.open(
    root,
    BookConfiguredAssistant(
      completeLocally: (request, _, token) {
        token.check();
        calls++;
        entered.complete();
        return reply.future;
      },
    ),
  );
  try {
    final whole = await _installWholeCatalog(fixture, skipLast: true);
    await expectLater(
      BookConfiguredWholeTranslation.inspectCatalog(
        fixture.books,
        _book,
        _catalog,
        CancellationToken(),
        () => true,
      ),
      throwsA(
        isA<MissingWholeTranslationChapters>().having(
          (error) => error.chapters,
          'chapters',
          [_last],
        ),
      ),
    );
    expect(await fixture.saved(), isEmpty);
    expect(calls, 0);
    await _saveWholeChapter(fixture, _last, _lastText);
    final plan = await fixture.grant();
    await fixture.scope.setLimits(
      plan,
      const BookAssistantBudget(requests: 1),
      CancellationToken(),
    );
    final stale = await whole.preview(plan, _target, CancellationToken());
    final store = fixture.books.store;
    await store.saveBook(
      _book,
      chapters: [_chapter, _last, _middle],
      favorite: true,
    );
    await expectLater(
      whole.run(
        stale,
        CancellationToken(),
        canDispatch: () async => true,
        report: (_) {},
        started: (_) {},
      ),
      throwsFormatException,
    );
    expect(await fixture.saved(), isEmpty);
    expect(calls, 0);
    await store.saveBook(_book, chapters: _catalog, favorite: true);
    final fresh = await whole.preview(plan, _target, CancellationToken());
    final running = expectLater(
      whole.run(
        fresh,
        CancellationToken(),
        canDispatch: () async => true,
        report: (_) {},
        started: (_) {},
      ),
      throwsFormatException,
    );
    await entered.future.timeout(const Duration(seconds: 6));
    await _saveWholeChapter(fixture, _last, '改过的第三章。');
    reply.complete(chatCompletionFixture('Old scope reply'));
    await running;
    final saved = (await fixture.saved()).single;
    expect(saved.completedChapters, 0);
    await expectLater(
      whole.preview(plan, _target, CancellationToken(), previous: saved),
      throwsFormatException,
    );
    expect(calls, 1);
  } finally {
    if (!reply.isCompleted) {
      reply.complete(chatCompletionFixture('unused fixture'));
    }
  }
}

Future<BookConfiguredWholeTranslation> _installWholeCatalog(
  _Fixture fixture, {
  bool skipLast = false,
}) async {
  await fixture.books.store.saveBook(_book, chapters: _catalog, favorite: true);
  await _saveWholeChapter(fixture, _middle, _middleText);
  if (!skipLast) await _saveWholeChapter(fixture, _last, _lastText);
  return BookConfiguredWholeTranslation(fixture.scope, _catalog);
}

Future<void> _saveWholeChapter(
  _Fixture fixture,
  BookChapter chapter,
  String text,
) async {
  final books = fixture.books;
  final evidence = await books.downloadGuard.capture(
    _book,
    chapter,
    _book,
    chapter,
  );
  final lease = books.downloadGuard.lease();
  await books.store.saveProvenText(
    _book,
    chapter,
    text,
    evidence,
    () => books.downloadGuard.validate(evidence, expected: lease),
  );
}

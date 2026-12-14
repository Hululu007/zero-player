part of 'book_configured_chapter_translation_test.dart';

const _watchParagraph = '守卫望向船队。🙂';
const _watchReply = 'The watch noticed a flotilla.';

Future<void> _reviewFrozenTerminology() async {
  final requests = <String>[];
  final fixture = await _Fixture.open(
    await _temporaryLibrary(),
    BookConfiguredAssistant(
      completeLocally: (request, id, token) async {
        token.check();
        requests.add(id);
        final body = request.jsonBody;
        return chatCompletionFixture(
          body.contains(_lastText)
              ? 'The flotilla docked.'
              : body.contains(_middleText)
              ? 'The fleet arrived.'
              : body.contains(_watchParagraph)
              ? _watchReply
              : body.contains('船队进入海湾。')
              ? 'The fleetwood entered.'
              : 'The FLEET approached the harbour.',
        );
      },
    ),
  );
  await _saveReviewGlossary(fixture, 'fleet');
  final whole = await _installWholeCatalog(fixture);
  await _saveWholeChapter(fixture, _last, '船队$_lastText');
  final plan = await fixture.grant();
  await fixture.scope.setLimits(
    plan,
    const BookAssistantBudget(requests: 4),
    CancellationToken(),
  );
  final first = await whole.preview(
    plan,
    _target,
    CancellationToken(),
    dependencies: _chain,
  );
  expect(await _runReviewFixture(whole, first), isFalse);
  final checkpoint = (await fixture.saved()).single;
  expect(checkpoint.completedChapters, 2);
  await _saveReviewGlossary(fixture, 'new fleet');
  final beforeReview = await fixture.scope.usage(plan);
  final review = await whole.reviewTerminology(
    plan,
    checkpoint,
    CancellationToken(),
  );
  expect((review.chapters, review.totalChapters, review.blocks), (2, 3, 4));
  expect((review.terms, review.matchedTerms), (3, 2));
  expect(review.findings.map((item) => (item.chapterIndex, item.blockIndex)), [
    (0, 1),
    (0, 2),
  ]);
  final firstFinding = review.findings.first;
  expect(
    firstFinding.terms.map(
      (term) => (term.source, term.translation, term.locked),
    ),
    unorderedEquals([('守卫', 'guard', true), ('船队', 'fleet', false)]),
  );
  final cited = await whole.readTerminologyFinding(
    plan,
    checkpoint,
    firstFinding,
    CancellationToken(),
  );
  expect(cited.translated, _watchReply);
  expect(cited.original.quote, _watchParagraph);
  expect(cited.original.displayVersion, fixture.scope.displayVersion);
  expect(cited.original.end - cited.original.start, _watchParagraph.length);
  final afterReview = await fixture.scope.usage(plan);
  expect(
    (afterReview.requests, afterReview.characters),
    (beforeReview.requests, beforeReview.characters),
  );
  expect((await fixture.saved()).single.toJson(), checkpoint.toJson());
  expect(requests, hasLength(4));
  await _checkReviewAfterResume(fixture, whole, plan, checkpoint);
  expect(requests, hasLength(5));
}

Future<void> _checkReviewAfterResume(
  _Fixture fixture,
  BookConfiguredWholeTranslation whole,
  BookModelPreflight plan,
  BookTranslationTask checkpoint,
) async {
  await fixture.scope.setLimits(
    plan,
    const BookAssistantBudget(requests: 5),
    CancellationToken(),
  );
  final remaining = await whole.preview(
    plan,
    _target,
    CancellationToken(),
    previous: checkpoint,
  );
  expect(await _runReviewFixture(whole, remaining), isTrue);
  final completed = (await fixture.saved()).single;
  final full = await whole.reviewTerminology(
    plan,
    completed,
    CancellationToken(),
  );
  expect((full.chapters, full.blocks), (3, 5));
  expect(full.findings.map((item) => (item.chapterIndex, item.blockIndex)), [
    (0, 1),
    (0, 2),
    (2, 0),
  ]);
  expect(full.findings.last.terms.single.translation, 'fleet');
  await fixture.app.externalSharingPolicy.setConsent(plan.target!, false);
  await expectLater(
    whole.readTerminologyFinding(
      plan,
      completed,
      full.findings.last,
      CancellationToken(),
    ),
    throwsFormatException,
  );
}

Future<void> _reviewMissingTranslation() async {
  final requests = <String>[];
  final fixture = await _Fixture.open(
    await _temporaryLibrary(),
    BookConfiguredAssistant(
      completeLocally: (_, id, token) async {
        token.check();
        requests.add(id);
        return chatCompletionFixture('A saved reply.');
      },
    ),
  );
  await _saveReviewGlossary(fixture, 'fleet');
  final whole = await _installWholeCatalog(fixture);
  final plan = await fixture.grant();
  final draft = await whole.preview(
    plan,
    _target,
    CancellationToken(),
    dependencies: _chain,
  );
  expect(await _runReviewFixture(whole, draft), isTrue);
  final task = (await fixture.saved()).single;
  final beforeReview = await fixture.scope.usage(plan);
  final review = await whole.reviewTerminology(plan, task, CancellationToken());
  final cancelled = CancellationToken()..cancel();
  await expectLater(
    whole.reviewTerminology(plan, task, cancelled),
    throwsA(isA<RequestCancelled>()),
  );
  final key = 'books_assistant:${_book.id}:${requests.first}';
  final store = fixture.books.store;
  final record = await store.readBookValue(_book, key) as Map;
  await store.writeBookValue(_book, key, {
    ...record,
    'result': 'A changed reply.',
  });
  await expectLater(
    whole.readTerminologyFinding(
      plan,
      task,
      review.findings.first,
      CancellationToken(),
    ),
    throwsFormatException,
  );
  await store.writeBookValue(_book, key, null);
  await expectLater(
    whole.reviewTerminology(plan, task, CancellationToken()),
    throwsFormatException,
  );
  expect(await store.readBookValue(_book, key), isNull);
  final afterReview = await fixture.scope.usage(plan);
  expect(
    (afterReview.requests, afterReview.characters),
    (beforeReview.requests, beforeReview.characters),
  );
  expect((await fixture.saved()).single.toJson(), task.toJson());
  expect(requests, hasLength(5));
}

Future<bool> _runReviewFixture(
  BookConfiguredWholeTranslation whole,
  ConfiguredWholeDraft draft,
) => whole.run(
  draft,
  CancellationToken(),
  canDispatch: () async => true,
  report: (_) {},
  started: (_) {},
);

Future<void> _saveReviewGlossary(_Fixture fixture, String translation) async {
  final glossary = BookTranslationGlossary(fixture.books.store);
  await glossary.save(
    book: _book,
    previous: await glossary.load(_book, () {}),
    terms: [
      BookGlossaryTerm(
        source: '船队',
        language: _target,
        translation: translation,
      ),
      const BookGlossaryTerm(
        source: '守卫',
        language: _target,
        translation: 'guard',
        locked: true,
      ),
      const BookGlossaryTerm(
        source: '指南针',
        language: _target,
        translation: 'compass',
      ),
      const BookGlossaryTerm(
        source: '船队',
        language: '法语',
        translation: 'flotte',
      ),
    ],
    check: () {},
  );
}

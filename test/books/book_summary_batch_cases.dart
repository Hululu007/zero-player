part of 'book_reading_selection_test.dart';

void _registerLocalSummaryBatchTests() {
  testWidgets(
    'local summary batches retain the saved block when quota stops a chapter',
    _summaryBatchQuota,
  );
  testWidgets(
    'a local summary batch cancelled before commit rolls back excerpts and usage',
    _summaryBatchRollback,
  );
}

Future<void> _summaryBatchQuota(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  addTearDown(() => fixture.finish(tester));
  await tester.runAsync(() async {
    final (overview, book, scope) = await _prepareLocalSummaryBatch(fixture);
    final assistant = overview.chapterSummary.assistant;
    final store = overview.books.store;
    await assistant.setUsageLimits(
      store,
      const BookAssistantBudget(requests: 1),
      () {},
    );
    await expectLater(
      _localSummaryBatch(overview, book, scope, () async => true),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('今日用量上限'),
        ),
      ),
    );
    expect((await assistant.usage(store)).requests, 1);

    await assistant.setUsageLimits(store, assistant.budget, () {});
    final completed = await _localSummaryBatch(
      overview,
      book,
      scope,
      () async => true,
    );
    expect(completed.single.points.map((point) => point.text), [
      summaryEarlyPoint,
      summaryLatePoint,
    ]);
    expect((await assistant.usage(store)).requests, 2);

    final cached = await _localSummaryBatch(overview, book, scope, () async {
      throw StateError('Cached summaries do not use the network gate');
    });
    expect(cached.single.points.map((point) => point.text), [
      summaryEarlyPoint,
      summaryLatePoint,
    ]);
    final chapterView = await _runIndividualSummary(
      overview,
      book,
      scope,
      cacheOnly: true,
    );
    expect(chapterView.map((item) => item.text), [
      summaryEarlyPoint,
      summaryLatePoint,
    ]);
    expect((await assistant.usage(store)).requests, 2);
  });
}

Future<void> _summaryBatchRollback(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  addTearDown(() => fixture.finish(tester));
  await tester.runAsync(() async {
    final (overview, book, scope) = await _prepareLocalSummaryBatch(fixture);
    final assistant = overview.chapterSummary.assistant;
    final store = overview.books.store;
    final enteringCommit = Completer<void>();
    final ready = Completer<bool>();
    final token = CancellationToken();
    var checks = 0;
    final rolledBack = expectLater(
      _localSummaryBatch(overview, book, scope, () async {
        if (++checks == 1) return true;
        enteringCommit.complete();
        return ready.future;
      }, token: token),
      throwsA(isA<RequestCancelled>()),
    );
    try {
      await enteringCommit.future.timeout(const Duration(seconds: 8));
    } finally {
      token.cancel();
      ready.complete(true);
    }
    await rolledBack;
    expect((await assistant.usage(store)).requests, 0);
    await expectLater(
      _localSummaryBatch(overview, book, scope, () async => false),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          contains('计费网络'),
        ),
      ),
    );
    expect((await assistant.usage(store)).requests, 0);
    final prior = await _runIndividualSummary(
      overview,
      book,
      scope,
      firstOnly: true,
    );
    expect(prior.single.text, summaryEarlyPoint);
    expect((await assistant.usage(store)).requests, 1);
    final completed = await _localSummaryBatch(
      overview,
      book,
      scope,
      () async => true,
    );
    expect(completed.single.blocks, 2);
    expect((await assistant.usage(store)).requests, 2);
  });
}

Future<List<BookAssistantResult>> _runIndividualSummary(
  BookSummaryOverview overview,
  Book book,
  BookSummaryScope scope, {
  bool cacheOnly = false,
  bool firstOnly = false,
}) async {
  final chapter = scope.chapters.single.chapter;
  final token = CancellationToken();
  final snapshot = await BookReadingSnapshotReader(
    overview.books,
  ).readLocal(book, chapter, token);
  final blocks = snapshot.visibleBlocks(
    BookReadingAssistant.chapterBlockLength,
    start: 0,
  );
  return overview.chapterSummary
      .run(
        book: book,
        chapter: chapter,
        snapshot: snapshot,
        blocks: (firstOnly ? blocks.take(1) : blocks).toList(),
        token: token,
        allowed: () => true,
        canDispatch: () async => true,
        cacheOnly: cacheOnly,
      )
      .toList();
}

Future<(BookSummaryOverview, Book, BookSummaryScope)> _prepareLocalSummaryBatch(
  MobileAppFixture fixture,
) async {
  final assistant = BookReadingAssistant(
    const ExtractiveBookAssistant(),
    purposes: ExtractiveBookAssistant.purposes,
    supportsCustomPrompts: false,
    budget: const BookAssistantBudget(requests: 4),
  );
  await fixture.initialize(assistant: assistant);
  final (book, chapter) = await _saveNovel(fixture);
  final books = fixture.services.books;
  await saveBookSummaryChapter(
    books,
    book,
    chapter,
    '$summaryEarlyPoint\n\n$summaryLatePoint',
  );
  final overview = BookSummaryOverview(
    books,
    BookChapterSummary(books, assistant),
  );
  final plan = await overview.prepare(
    book: book,
    current: chapter,
    catalog: [chapter],
    check: () {},
  );
  return (overview, book, plan.scope(1));
}

Future<List<BookSummaryChapterResult>> _localSummaryBatch(
  BookSummaryOverview overview,
  Book book,
  BookSummaryScope scope,
  Future<bool> Function() canDispatch, {
  CancellationToken? token,
}) => overview
    .run(
      book: book,
      plan: scope.chapters,
      token: token ?? CancellationToken(),
      allowed: () => true,
      canDispatch: canDispatch,
      visibleStart: (_, _) => 0,
    )
    .toList();

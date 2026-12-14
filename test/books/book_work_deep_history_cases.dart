part of 'book_work_performance_test.dart';

const _stageFirst = _chapterCount - 12;
const _stageLast = _chapterCount - 1;
const _deepOutline = '万章末段写作提纲';
const _deepVisibleFact = '守门人现在改用第三盏灯。';
const _deepFutureFact = '最后才知道灯号来自暗室。';
const _deepLastEdit = deepWorkFirstEdit + deepWorkEditCount - 1;

Future<void> _verifyDeepWorkHistory() async {
  const input = String.fromEnvironment('BOOK_WORK_PERFORMANCE_FIXTURE');
  const cached = String.fromEnvironment('BOOK_WORK_DEEP_HISTORY_DATABASE');
  final cache = cached.isEmpty ? null : File(cached);
  final hasCache = cache != null && await cache.exists();
  final root = await Directory.systemTemp.createTemp('zero-deep-work-history-');
  final file = File('${root.path}/library.sqlite');
  if (hasCache) {
    await cache.copy(file.path);
  } else if (input.isNotEmpty) {
    await File(input).copy(file.path);
  }
  final services = AppServices.scoped(root, AppDatabase(file));
  final counters = PerformanceCounters.enabled;
  addTearDown(() async {
    PerformanceCounters.enabled = counters;
    PerformanceCounters.reset();
    await services.close();
    await root.delete(recursive: true);
  });
  final (book, chapters) = await _prepareLibrary(
    services,
    downloaded: hasCache || input.isNotEmpty,
  );
  final token = CancellationToken();
  final first = BookChapterVariants(services.books, book, chapters.first);
  final seeded = Stopwatch()..start();
  final branch = hasCache
      ? (await first.workBranches(token)).single
      : await _seedDeepWorkBranch(first, chapters, token);
  if (!hasCache && cache != null) {
    await _fileBytes(file, services.db);
    await file.copy(cache.path);
  }
  seeded.stop();
  final older = await _halfwayWorkVersion(first, branch, token);
  PerformanceCounters.enabled = true;
  final metrics = <String, Object>{};
  final reading = await _measureDeepOperation(
    'openHead',
    metrics,
    () => _openDeepWork(first, branch.id, null, token),
  );
  expect(reading.chapters.length, _chapterCount);
  expect(
    reading.adoptedChaptersBefore(_stageFirst).length,
    deepWorkEditCount + 1,
  );
  final story = await _measureDeepOperation(
    'fullStory',
    metrics,
    () => reading.storyIndex(1, _stageLast, token),
  );
  expect(
    story.notes.any((item) => item.entry.content == _deepFutureFact),
    false,
  );
  final outline = story.notes.singleWhere(
    (item) => item.entry.subject == _deepOutline,
  );
  await _measureWritingNavigator(reading, outline, token, metrics);
  final narrow = await _measureDeepStage(
    reading,
    branch,
    outline,
    _stageFirst - 1,
    token,
    metrics,
  );
  final wide = await _measureDeepStage(
    reading,
    branch,
    outline,
    1,
    token,
    metrics,
  );
  final old = await _measureDeepOperation(
    'openHistorical',
    metrics,
    () => _openDeepWork(first, branch.id, older.id, token),
  );
  expect(old.canEditStory, false);
  expect(
    old.adoptedChaptersBefore(_stageFirst).length,
    deepWorkEditCount ~/ 2 + 1,
  );
  expect((await old.read(chapters[_deepLastEdit - 1], token)).body, _body);
  expect(
    (await reading.read(chapters[_deepLastEdit - 1], token)).body,
    deepWorkDraft(_deepLastEdit),
  );
  debugPrintSynchronously(
    'ZP_AI_DEEP_HISTORY ${jsonEncode({'chapters': chapters.length, 'adopted': deepWorkEditCount + 1, 'headRevisions': branch.count, 'historicalRevision': older.number, 'fixturePreparationMs': seeded.elapsedMilliseconds, 'plannedChapters': wide.chapters.length, 'narrowContexts': _contextDigest(narrow), 'wideContexts': _contextDigest(wide), 'processMaxRssBytes': ProcessInfo.maxRss, 'metrics': metrics})}',
  );
}

Future<void> _measureWritingNavigator(
  BookWorkReading reading,
  BookWorkStoryNote outline,
  CancellationToken token,
  Map<String, Object> metrics,
) async {
  final outlines = await _measureDeepOperation(
    'writingOutlines',
    metrics,
    () => reading.writingOutlines(_stageLast, token),
  );
  expect(outlines.single.entry.digest, outline.entry.digest);
  expect(await reading.writingOutlines(_stageFirst - 1, token), isEmpty);
  final progress = await _measureDeepOperation(
    'writingProgress',
    metrics,
    () async => reading.writingProgress(_chapterCount, token: token),
  );
  final counts = progress.counts();
  expect(counts.adopted, deepWorkEditCount + 1);
  expect(counts.unwritten, _chapterCount - counts.adopted);
  expect(counts.review, 0);
  expect(counts.unavailable, 0);
  expect(progress.nextRange(_stageFirst, _stageLast), (
    first: _stageFirst,
    last: _stageLast,
    factsFrom: _stageFirst,
  ));
  final full = metrics['fullStory'] as List<Map<String, int>>;
  final indexed = metrics['writingOutlines'] as List<Map<String, int>>;
  expect(
    indexed.map((sample) => sample['queries']!),
    everyElement(lessThan(full.first['queries']!)),
  );
}

Future<BookWorkBranch> _seedDeepWorkBranch(
  BookChapterVariants first,
  List<BookChapter> chapters,
  CancellationToken token,
) async {
  final book = first.book;
  final source = await BookReadingSnapshotReader(
    first.books,
  ).readLocal(book, chapters.first, token);
  final beginning = await first.adoptOriginalWorkDraft(
    anchor: source.chapterAnchor(0, source.body.length),
    draft: '初章在码头点亮两盏灯。',
    name: '万章连续采用稿',
    token: token,
  );
  final rewritten = await appendDeepWorkEdits(
    first,
    beginning,
    chapters,
    token,
    first: deepWorkFirstEdit,
    last: _deepLastEdit,
  );
  final outline = await first.saveWorkStoryEntry(
    expected: rewritten,
    chapterId: first.chapter.id,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.outline,
      subject: _deepOutline,
      content: '最后阶段回顾此前采用的灯号线索。',
      activeChapters: (first: _stageFirst, last: _chapterCount),
    ),
    entryDigest: null,
    token: token,
  );
  var head = outline;
  for (final (number, text) in [
    (_stageFirst + 1, _deepVisibleFact),
    (_chapterCount, _deepFutureFact),
  ]) {
    final chapter = chapters[number - 1];
    head = await first.saveWorkStoryEntry(
      expected: head,
      chapterId: chapter.id,
      entry: BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '第 $number 章灯号',
        property: '来历',
        content: text,
        activeChapters: (first: number, last: null),
        checked: true,
      ),
      entryDigest: null,
      token: token,
    );
  }
  return head;
}

Future<BookWorkRevision> _halfwayWorkVersion(
  BookChapterVariants first,
  BookWorkBranch branch,
  CancellationToken token,
) async {
  String? before;
  while (true) {
    final page = await first.workHistory(branch.id, token, before: before);
    final older = page
        .where((item) => item.number == deepWorkEditCount ~/ 2 + 1)
        .firstOrNull;
    if (older != null) return older;
    if (page.isEmpty) throw StateError('Halfway fixture revision is missing');
    before = page.last.id;
  }
}

Future<BookWorkReading> _openDeepWork(
  BookChapterVariants first,
  String branchId,
  String? revision,
  CancellationToken token,
) async {
  final opened = await first.openWorkVersion(branchId, revision, token);
  return BookWorkReading.fromWork(
    variants: first,
    branch: opened.branch,
    revision: opened.revision,
    edition: opened.edition,
  );
}

Future<BookWorkStagePlan> _measureDeepStage(
  BookWorkReading reading,
  BookWorkBranch branch,
  BookWorkStoryNote outline,
  int factsFrom,
  CancellationToken token,
  Map<String, Object> metrics,
) async {
  const budget = BookAssistantBudget();
  final scope = BookWorkStageScope(
    range: (first: _stageFirst, last: _stageLast, factsFrom: factsFrom),
    dependencies: const {
      _stageFirst + 1: {_stageFirst},
    },
    budget: budget,
    adoptedChapters: const [_deepLastEdit],
  );
  final plan = await _measureDeepOperation(
    factsFrom == 1 ? 'stageExpanded' : 'stageRecent',
    metrics,
    () => BookWorkStagePlan.prepare(
      reading: reading,
      branch: branch,
      outline: outline,
      scope: scope,
      limits: budget,
      checkScope: (_) {},
      token: token,
    ),
  );
  expect(plan.chapters.map((item) => item.number), scope.numbers);
  for (final item in plan.chapters) {
    expect(item.anchor.quote, _body);
    expect(
      item.facts.adoptedChanges.single.after,
      deepWorkDraft(_deepLastEdit),
    );
    expect(item.facts.json, isNot(contains(_deepFutureFact)));
    expect(
      item.facts.json.contains(_deepVisibleFact),
      item.number > _stageFirst,
    );
  }
  return plan;
}

String _contextDigest(BookWorkStagePlan plan) => versionTextDigest(
  jsonEncode(plan.chapters.map((item) => item.facts.json).toList()),
);

Future<T> _measureDeepOperation<T>(
  String label,
  Map<String, Object> metrics,
  Future<T> Function() operation,
) async {
  final samples = <Map<String, int>>[];
  late T result;
  for (var sample = 0; sample < 3; sample++) {
    PerformanceCounters.reset();
    final timer = Stopwatch()..start();
    result = await operation();
    timer.stop();
    final counts = PerformanceCounters.snapshot();
    expect(counts['network.started'] ?? 0, 0);
    samples.add({
      'elapsedUs': timer.elapsedMicroseconds,
      'queries': counts['db.queries'] ?? 0,
      'rows': counts['db.rows'] ?? 0,
    });
  }
  metrics[label] = samples;
  return result;
}

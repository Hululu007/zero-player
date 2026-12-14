part of 'phase_two_work_edition_test.dart';

Future<void> verifyLongBranchNavigationPerformance(WidgetTester tester) async {
  // Profile builds require an input client ID for directory filtering.
  if (!tester.testTextInput.isRegistered) {
    tester.testTextInput.register();
    addTearDown(tester.testTextInput.unregister);
  }
  final root = await Directory.systemTemp.createTemp('zero-branch-navigation-');
  final calls = <_LongWritingCall>[];
  final lateReply = Completer<String>();
  final services = _longWritingApp(root, calls, lateReply);
  final enabled = PerformanceCounters.enabled;
  try {
    await _prepareTrialShelf(services);
    final book = await _seedSearchCorpus(services);
    final branch = await _seedLongWritingBranch(services, book);
    PerformanceCounters.enabled = true;
    await _openLongWritingVersion(tester, services, book, branch.count);
    if (Platform.isAndroid) {
      expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
    }

    final beforeStorage = await _navigationStorage(root);
    final before = PerformanceCounters.snapshot();
    final firstRss = ProcessInfo.currentRss;
    final (samples, after) = await _measureBranchJumps(tester, branch);
    int delta(String key) => (after[key] ?? 0) - (before[key] ?? 0);
    expect(delta('network.started'), 0);
    expect(calls, isEmpty);
    final entry = (await services.books.store.entry(book))!;
    final variants = BookChapterVariants(
      services.books,
      book,
      entry.chapters.first,
    );
    final reopened = (await variants.workBranches(CancellationToken())).single;
    expect(reopened.head, branch.head);
    expect(reopened.count, branch.count);
    final report = {
      'chapters': entry.chapters.length,
      'version': branch.count,
      'sampleCount': samples.length,
      'p95Milliseconds': _navigationP95(samples, 'microseconds'),
      'filterP95Milliseconds': _navigationP95(samples, 'filterMicroseconds'),
      'openP95Milliseconds': _navigationP95(samples, 'openMicroseconds'),
      'bodyFrameP95Milliseconds': _navigationP95(samples, 'bodyFrameUs'),
      'timedFrames': samples.where((s) => s.containsKey('bodyRasterUs')).length,
      'startupReaderRssBytes': firstRss,
      'peakProcessRssBytes': ProcessInfo.maxRss,
      'beforeStorage': beforeStorage,
      'afterStorage': await _navigationStorage(root),
      'databaseQueries': delta('db.queries'),
      'networkRequests': delta('network.started'),
    };
    debugPrintSynchronously('ZP_BRANCH_JUMP_MEASURED ${jsonEncode(report)}');
    for (final sample in samples) {
      debugPrintSynchronously('ZP_BRANCH_JUMP_SAMPLE ${jsonEncode(sample)}');
    }
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    if (!lateReply.isCompleted) lateReply.complete('');
    PerformanceCounters.enabled = enabled;
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<(List<Map<String, Object>>, Map<String, int>)> _measureBranchJumps(
  WidgetTester tester,
  BookWorkBranch branch,
) async {
  final samples = <Map<String, Object>>[];
  final frames = <int, FrameTiming>{};
  void collect(List<FrameTiming> batch) {
    for (final timing in batch) {
      frames[timing.frameNumber] = timing;
    }
  }

  tester.binding.addTimingsCallback(collect);
  final Map<String, int> after;
  try {
    for (var attempt = 0; attempt < 10; attempt++) {
      samples.add(
        await _measureChapterOpening(
          tester,
          branch,
          _lastNumber,
          _longLastChange,
        ),
      );
      samples.add(
        await _measureChapterOpening(tester, branch, 1, _longEarlyChange),
      );
    }
    after = PerformanceCounters.snapshot();
    // The engine batches raster timings. Keep this wait outside the samples.
    if (!frames.containsKey(samples.last['bodyFrame'])) {
      await Future<void>.delayed(const Duration(milliseconds: 1200));
    }
  } finally {
    tester.binding.removeTimingsCallback(collect);
  }
  for (final sample in samples) {
    final timing = frames[sample['bodyFrame']];
    if (timing != null) {
      sample['bodyBuildUs'] = timing.buildDuration.inMicroseconds;
      sample['bodyRasterUs'] = timing.rasterDuration.inMicroseconds;
    }
  }
  return (samples, after);
}

Future<Map<String, Object>> _measureChapterOpening(
  WidgetTester tester,
  BookWorkBranch branch,
  int chapter,
  String body,
) async {
  final trace = _ChapterFrameTrace(tester, body);
  final ({Duration filter, Duration open}) elapsed;
  try {
    elapsed = await _jumpContinuity(
      tester,
      chapter,
      body,
      expectFirstMatch: true,
      onChapterPress: trace.start,
    );
  } finally {
    trace.stop();
  }
  expect(trace.bodyFrameUs, inInclusiveRange(1, elapsed.open.inMicroseconds));
  final reader = tester.widget<BookReaderPage>(find.byType(BookReaderPage));
  expect(reader.workReading?.live, (branch: branch.id, revision: branch.head!));
  return {
    'chapter': chapter,
    'microseconds': (elapsed.filter + elapsed.open).inMicroseconds,
    'filterMicroseconds': elapsed.filter.inMicroseconds,
    'openMicroseconds': elapsed.open.inMicroseconds,
    'pressUtcUs': trace.pressUtcUs,
    'firstFrameUs': trace.firstFrameUs,
    'bodyFrameUs': trace.bodyFrameUs,
    'bodyFrame': trace.bodyFrame,
    'framesToBody': trace.frameCount,
    'queriesToBody': trace.queries,
    'observationDelayUs': elapsed.open.inMicroseconds - trace.bodyFrameUs,
    'rssBytes': ProcessInfo.currentRss,
  };
}

// The test polls the widget tree. Record the first frame containing the
// requested edition independently, without scheduling any extra frames.
final class _ChapterFrameTrace {
  _ChapterFrameTrace(this.tester, this.body);
  final WidgetTester tester;
  final String body;
  final _watch = Stopwatch();
  int pressUtcUs = 0, firstFrameUs = 0, bodyFrameUs = 0, bodyFrame = -1;
  int frameCount = 0, queries = 0;

  void start() {
    pressUtcUs = DateTime.now().microsecondsSinceEpoch;
    _watch.start();
    queries = PerformanceCounters.snapshot()['db.queries'] ?? 0;
    tester.binding.addPostFrameCallback(_frame);
  }

  void _frame(Duration _) {
    if (!_watch.isRunning) return;
    final now = _watch.elapsedMicroseconds;
    if (++frameCount == 1) firstFrameUs = now;
    // A tester.pump may still be pending here. Inspect the rendered tree
    // directly without starting another guarded WidgetTester operation.
    final viewport = find.byType(ReaderViewport).evaluate().lastOrNull?.widget;
    if (viewport is ReaderViewport && viewport.text.contains(body)) {
      bodyFrameUs = now;
      bodyFrame = tester.binding.platformDispatcher.frameData.frameNumber;
      queries = (PerformanceCounters.snapshot()['db.queries'] ?? 0) - queries;
      stop();
    } else {
      tester.binding.addPostFrameCallback(_frame);
    }
  }

  void stop() => _watch.stop();
}

double _navigationP95(List<Map<String, Object>> samples, String metric) {
  final timings = samples.map((sample) => sample[metric]! as int).toList()
    ..sort();
  return timings[(timings.length * .95).ceil() - 1] / 1000;
}

Future<Map<String, int>> _navigationStorage(Directory root) async {
  final database = File('${root.path}/writing.sqlite');
  final journal = File('${database.path}-wal');
  return {
    'databaseBytes': await database.length(),
    'walBytes': await journal.exists() ? await journal.length() : 0,
  };
}

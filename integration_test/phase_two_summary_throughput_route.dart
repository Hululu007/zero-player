part of 'phase_two_local_excerpt_test.dart';

const _summaryThroughputReadable = summaryThroughputChapters - 1;
const _summaryPauseAt = 1500;
const _summaryStart = '总结可处理章节';
const _summaryPaused = '已暂停，重新开始会读取已完成的摘要';
const _observeAndroidSummaryLifecycle = bool.fromEnvironment(
  'PHASE_TWO_SUMMARY_ANDROID_LIFECYCLE',
);

Future<void> _checkSummaryThroughput(WidgetTester tester) => _withOfflineReader(
  tester,
  '$summaryEarlyPoint\n\n$summaryLatePoint',
  (services) async {
    if (_observeAndroidSummaryLifecycle) {
      expect(Platform.isAndroid, isTrue);
      final metered = await PlatformServices.queryMeteredConnection();
      expect(metered, isTrue);
      debugPrintSynchronously('ZP_SUMMARY_ANDROID_METERED reported=$metered');
    }
    await _runSummaryWorkload(tester, services);
  },
  fullCatalog: true,
  setupCatalog: (services, book, first) async {
    final timer = Stopwatch()..start();
    await saveSummaryThroughputFixture(services.books, book, first);
    debugPrintSynchronously(
      'ZP_SUMMARY_THROUGHPUT_SEED chapters=$summaryThroughputChapters ms=${timer.elapsedMilliseconds}',
    );
  },
);

Future<void> _runSummaryWorkload(
  WidgetTester tester,
  AppServices services,
) async {
  final books = services.books;
  Future<BookAssistantUsage> usage() =>
      books.readingAssistant!.usage(books.store);
  final start = await usage();
  final prepare = _SummaryPhase('prepare');
  await _showVolumeOverview(tester);
  await _tapOverview(tester, find.text('整本书'));
  await _until(
    tester,
    () => find
        .text('$_summaryThroughputReadable / $summaryThroughputChapters 章可处理')
        .evaluate()
        .isNotEmpty,
  );
  prepare.report(0, 0);

  final first = _SummaryPhase('first');
  await _tapOverview(tester, find.text(_summaryStart));
  await _waitSummaryThroughput(tester, first, _summaryPauseAt);
  final pause = Stopwatch()..start();
  if (_observeAndroidSummaryLifecycle) {
    await _pauseSummaryFromAndroid(tester, usage);
  } else {
    await _tap(tester, find.text('暂停'));
  }
  await _until(
    tester,
    () =>
        find.text(_summaryPaused).evaluate().isNotEmpty &&
        find.byType(LinearProgressIndicator).evaluate().isEmpty,
  );
  final paused = _summaryThroughputCompleted(tester);
  final pausedUse = await usage();
  expect(
    paused,
    inInclusiveRange(_summaryPauseAt, _summaryThroughputReadable - 1),
  );
  expect(
    pausedUse.requests - start.requests,
    inInclusiveRange(
      paused * 2,
      (paused + BookReadingSnapshotBatch.chapterLimit) * 2,
    ),
  );
  first.report(
    paused,
    pausedUse.requests - start.requests,
    pauseMs: pause.elapsedMilliseconds,
  );

  final resume = _SummaryPhase('resume');
  await _tapOverview(tester, find.text(_summaryStart));
  await _waitSummaryThroughput(tester, resume, paused + 1);
  final nextMs = resume.timer.elapsedMilliseconds;
  await _waitSummaryThroughput(
    tester,
    resume,
    _summaryThroughputReadable,
    idle: true,
  );
  final completed = await usage();
  expect(completed.requests - start.requests, _summaryThroughputReadable * 2);
  expect(
    completed.requests - pausedUse.requests,
    lessThanOrEqualTo((_summaryThroughputReadable - paused) * 2),
  );
  resume.report(
    _summaryThroughputReadable,
    completed.requests - pausedUse.requests,
    firstNewMs: nextMs,
  );

  await _tap(tester, find.text('关闭'));
  await _until(tester, () => find.text('整书提要').evaluate().isEmpty);
  await _showVolumeOverview(tester);
  await _tapOverview(tester, find.text('整本书'));
  final replay = _SummaryPhase('reopen');
  await _tapOverview(tester, find.text(_summaryStart));
  await _waitSummaryThroughput(
    tester,
    replay,
    _summaryThroughputReadable,
    idle: true,
  );
  final read = await usage();
  expect(read, completed);
  replay.report(_summaryThroughputReadable, read.requests - completed.requests);
  await _checkSummaryThroughputCitation(tester);
  debugPrintSynchronously(
    'ZP_SUMMARY_THROUGHPUT_OK chapters=$summaryThroughputChapters completed=$_summaryThroughputReadable gap=$summaryThroughputGap blocks=${completed.requests - start.requests} characters=${completed.characters - start.characters} occurrence=2 network=0',
  );
}

Future<void> _pauseSummaryFromAndroid(
  WidgetTester tester,
  Future<BookAssistantUsage> Function() usage,
) async {
  expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
  expect(find.byType(LinearProgressIndicator), findsOneWidget);
  final paused = Completer<void>();
  final resumed = Completer<void>();
  final listener = AppLifecycleListener(
    onPause: () {
      if (!paused.isCompleted) paused.complete();
    },
    onResume: () {
      if (paused.isCompleted && !resumed.isCompleted) resumed.complete();
    },
  );
  try {
    final chapters = _summaryThroughputCompleted(tester);
    debugPrintSynchronously(
      'ZP_SUMMARY_ANDROID_READY pid=$pid chapters=$chapters',
    );
    await paused.future.timeout(const Duration(seconds: 45));

    final background = Stopwatch()..start();
    final checkpoint = await usage();
    await Future<void>.delayed(const Duration(seconds: 3));
    expect(tester.binding.lifecycleState, AppLifecycleState.paused);
    expect(await usage(), checkpoint);
    debugPrintSynchronously(
      'ZP_SUMMARY_ANDROID_STABLE blocks=${checkpoint.requests} '
      'characters=${checkpoint.characters} ms=${background.elapsedMilliseconds}',
    );

    await resumed.future.timeout(const Duration(seconds: 45));
    expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
    expect(await usage(), checkpoint);
    debugPrintSynchronously('ZP_SUMMARY_ANDROID_RESUMED pid=$pid');
  } finally {
    listener.dispose();
  }
}

final _summaryProgressPattern = RegExp(r'^已完成 (\d+) / \d+ 章$');

int _summaryThroughputCompleted(WidgetTester tester) {
  final overview = find.widgetWithText(AlertDialog, '整书提要');
  final children = find.descendant(of: overview, matching: find.byType(Text));
  for (final label in tester.widgetList<Text>(children)) {
    if (_summaryProgressPattern.firstMatch(label.data ?? '')
        case final match?) {
      return int.parse(match.group(1)!);
    }
  }
  return 0;
}

Future<void> _waitSummaryThroughput(
  WidgetTester tester,
  _SummaryPhase phase,
  int minimum, {
  bool idle = false,
}) async {
  final limit = Stopwatch()..start();
  var nextReport = 15;
  var current = 0;
  while (limit.elapsed < const Duration(minutes: 7)) {
    await tester.pump(const Duration(milliseconds: 32));
    await Future<void>.delayed(const Duration(milliseconds: 32));
    current = _summaryThroughputCompleted(tester);
    phase.sampleMemory();
    final busy = find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
    if (current >= minimum && (!idle || !busy)) return;
    if (!busy && current < minimum) {
      if (find.text(_summaryPaused).evaluate().isEmpty) break;
      final state = tester.binding.lifecycleState;
      if (state == null || state == AppLifecycleState.resumed) {
        phase.additionalPauses++;
        debugPrintSynchronously(
          'ZP_SUMMARY_THROUGHPUT_CONTINUE phase=${phase.name} chapters=$current state=${state?.name}',
        );
        await _tapOverview(tester, find.text(_summaryStart));
      }
    }
    if (limit.elapsed.inSeconds >= nextReport) {
      debugPrintSynchronously(
        'ZP_SUMMARY_THROUGHPUT_PROGRESS phase=${phase.name} chapters=$current target=$minimum elapsedMs=${phase.timer.elapsedMilliseconds}',
      );
      nextReport += 15;
    }
  }
  final overview = find.widgetWithText(AlertDialog, '整书提要');
  final labels = tester
      .widgetList<Text>(
        find.descendant(of: overview, matching: find.byType(Text)),
      )
      .take(16)
      .map((widget) => widget.data)
      .toList();
  fail(
    'Summary ${phase.name} reached $current/$minimum in ${limit.elapsed}, '
    'state=${tester.binding.lifecycleState?.name}: $labels',
  );
}

Future<void> _checkSummaryThroughputCitation(WidgetTester tester) async {
  await _tapOverview(tester, find.text('缺章明细（1）'));
  expect(find.text('第 $summaryThroughputGap 章'), findsOneWidget);
  await _tapOverview(tester, find.text('分卷提要'));
  await _tapOverview(tester, find.text(summaryThroughputLastVolume));
  final late = find.widgetWithText(ListTile, summaryLatePoint);
  await _tapOverview(
    tester,
    find.descendant(
      of: late,
      matching: find.text('查看第 $summaryThroughputChapters 章原文'),
    ),
  );
  final reader = find.byType(ReaderViewport);
  await _until(
    tester,
    () =>
        tester.widgetList<ReaderViewport>(reader).lastOrNull?.highlight != null,
  );
  final view = tester.widgetList<ReaderViewport>(reader).last;
  final range = view.highlight!;
  expect(view.text.substring(range.start, range.end), summaryLatePoint);
  expect(range.start, greaterThan(view.text.indexOf(summaryRepeatedPhrase)));
}

final class _SummaryPhase {
  _SummaryPhase(this.name);

  final String name;
  final timer = Stopwatch()..start();
  final start = PerformanceCounters.snapshot();
  final entryRss = ProcessInfo.currentRss;
  int peakRss = ProcessInfo.currentRss;
  int additionalPauses = 0;

  void sampleMemory() {
    final current = ProcessInfo.currentRss;
    if (current > peakRss) peakRss = current;
  }

  void report(int chapters, int blocks, {int? firstNewMs, int? pauseMs}) {
    timer.stop();
    sampleMemory();
    final end = PerformanceCounters.snapshot();
    int count(String key) => (end[key] ?? 0) - (start[key] ?? 0);
    final metrics = {
      'phase': name,
      'chapters': chapters,
      'newBlocks': blocks,
      'ms': timer.elapsedMilliseconds,
      'queries': count('db.queries'),
      'statements': count('db.statements'),
      'notifications': count('db.notifications'),
      'entryRssBytes': entryRss,
      'sampledPeakRssBytes': peakRss,
      'additionalPauses': additionalPauses,
      'firstNewMs': ?firstNewMs,
      'pauseMs': ?pauseMs,
    };
    debugPrintSynchronously(
      'ZP_SUMMARY_THROUGHPUT_PHASE ${jsonEncode(metrics)}',
    );
  }
}

part of 'phase_two_local_voice_test.dart';

const _chapterOneSpeech =
    'The first lantern marks the turning beside the river.';
const _chapterTwoSpeech =
    'The second lantern guides the ferry towards the wharf.';
const _blockedChapterSpeech = '这份合成夹具中的正文命中色情过滤。';

Future<void> _systemChapterHandoff(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('native-sapi-chapters-');
  final services = await AppServices.create(dataDirectory: root);
  final previous = PerformanceCounters.enabled;
  try {
    final (book, chapters) = await _seedNativeVoiceChapters(services, const [
      _chapterOneSpeech,
      _chapterTwoSpeech,
      _blockedChapterSpeech,
    ]);
    PerformanceCounters.enabled = true;
    final network = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _mountReader(
      tester,
      services,
      book,
      chapters.first,
      chapters: chapters,
    );
    await _tapSpeech(tester, '阅读菜单');
    await _tapSpeech(tester, '从当前位置朗读');
    final speech = services.readerSpeech;
    await _expectChapterSpeech(tester, speech, _chapterOneSpeech);
    await _tapSpeech(tester, '暂停朗读');
    await _until(tester, () => speech.status == ReaderSpeechStatus.paused);
    await _tapSpeech(tester, '定时停止');
    await _tapSpeechText(tester, '15 分钟后');
    final stopAt = speech.stopAt;
    expect(stopAt, isNotNull);
    await _tapSpeech(tester, '朗读下一章');
    await _expectChapterSpeech(
      tester,
      speech,
      _chapterTwoSpeech,
      status: ReaderSpeechStatus.paused,
    );
    expect(speech.stopAt, stopAt);
    await _tapSpeech(tester, '继续朗读');
    await _expectChapterSpeech(tester, speech, _chapterTwoSpeech);
    await _tapSpeech(tester, '朗读上一章');
    await _expectChapterSpeech(tester, speech, _chapterOneSpeech);
    await _tapSpeech(tester, '朗读下一章');
    await _expectChapterSpeech(tester, speech, _chapterTwoSpeech);
    await _tapSpeech(tester, '朗读下一章');
    await _until(
      tester,
      () => find.textContaining('章节正文触发成人内容过滤').evaluate().isNotEmpty,
    );
    expect(speech.status, ReaderSpeechStatus.idle);
    expect(speech.stopAt, isNull);
    expect(speech.range, isNull);
    expect(find.byType(ReaderViewport), findsNothing);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, network);
  } finally {
    PerformanceCounters.enabled = previous;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _cachedChapterHandoff(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('native-cached-chapters-');
  final provider = FakeBookSpeechProvider(
    render: (_, _) async => sampleSpeechWave(milliseconds: 3000),
  );
  final services = await _library(root, provider);
  final previous = PerformanceCounters.enabled;
  const first = '第一章句子。';
  const second = '第二章句子🙂。';
  try {
    final (book, chapters) = await _seedNativeVoiceChapters(services, [
      first,
      second,
    ]);
    PerformanceCounters.enabled = true;
    final network = PerformanceCounters.snapshot()['network.started'] ?? 0;
    await _mountReader(
      tester,
      services,
      book,
      chapters.first,
      chapters: chapters,
    );
    await _tapSpeech(tester, '阅读菜单');
    await _tapSpeech(tester, '从当前位置朗读');
    await _chooseLocal(tester);
    final speech = services.readerSpeech;
    await _expectChapterSpeech(tester, speech, first);
    expect(provider.calls, [first]);
    await _tapSpeech(tester, '朗读下一章');
    await _expectChapterSpeech(tester, speech, second);
    expect(provider.calls, [first, second]);
    await _tapSpeech(tester, '朗读上一章');
    await _expectChapterSpeech(tester, speech, first);
    await _tapSpeech(tester, '朗读下一章');
    await _expectChapterSpeech(tester, speech, second);
    expect(provider.calls, [first, second]);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, network);
  } finally {
    PerformanceCounters.enabled = previous;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _expectChapterSpeech(
  WidgetTester tester,
  ReaderOfflineSpeech speech,
  String text, {
  ReaderSpeechStatus status = ReaderSpeechStatus.playing,
}) => _until(
  tester,
  () {
    final range = speech.range;
    final views = find.byType(ReaderViewport).evaluate();
    if (speech.status != status || range == null || views.length != 1) {
      return false;
    }
    final shown = (views.single.widget as ReaderViewport).text;
    return range.end <= shown.length &&
        shown.substring(range.start, range.end) == text;
  },
  failure: () =>
      speech.status == ReaderSpeechStatus.failed ? speech.message : null,
);

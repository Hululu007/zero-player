part of 'epub_revision_test.dart';

const _publicationFirstHit = 'The lantern was lit before sunset.';
const _publicationSecondHit = 'The lantern is moved later.';

Future<void> verifyPublicationQuestionSearch(
  WidgetTester tester,
  PublicationFormat format,
) async {
  final fixture = MobileAppFixture();
  final sent = <String>[];
  await tester.runAsync(
    () => fixture.initialize(
      configuredAssistant: BookConfiguredAssistant(
        completeLocally: (request, _, token) async {
          token.check();
          sent.add(request.jsonBody);
          return chatCompletionFixture(
            citedQuestionFixture([
              {
                'kind': 'source',
                'text': _epubClaim,
                'chapter': 2,
                'quote': _quote,
                'occurrence': 2,
              },
            ]),
          );
        },
      ),
    ),
  );
  addTearDown(() => _closeReader(tester, fixture, keepEvidence: false));
  final source = File(
    '${fixture.directory.path}/question-search.${format.name}',
  );
  final original = _publicationCorpusFixture(format);
  await tester.runAsync(() async {
    await source.writeAsBytes(original);
    await _configurePublicationQuestion(fixture.services);
  });
  final counters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  addTearDown(() => PerformanceCounters.enabled = counters);
  final requests = PerformanceCounters.snapshot()['network.started'];
  final managed = await _openFromPublicationShelf(tester, fixture, source);
  final viewport = find.byType(EpubHtmlViewport);
  await fixture.waitFor(tester, () => viewport.evaluate().isNotEmpty);
  expect(
    tester.widget<EpubHtmlViewport>(viewport).source.text,
    contains(_publicationFirstHit),
  );
  await _openPublicationReaderAction(tester, fixture, '检索正文问答');
  await _choosePublicationCorpus(tester, fixture);
  await _approvePublicationQuestion(tester, fixture);
  final review = await _previewPublicationQuestion(
    tester,
    fixture,
    _epubQuestion,
    inputLabel: '关于所选章节的问题',
  );
  final material = _publicationQuestionMaterial(review);
  final sources = material['sources'] as List;
  expect(sources.map((source) => source['chapter']), [1, 2]);
  expect(sources[0]['text'], contains(_publicationFirstHit));
  expect(sources[0]['text'], isNot(contains(_publicationSecondHit)));
  expect(sources[1]['text'], contains(_publicationSecondHit));
  expect(sent, isEmpty);
  await _routeTap(tester, fixture, find.text('确认执行一次'));
  await _routeTap(tester, fixture, find.text('查看原文出处'));
  await fixture.waitFor(tester, () {
    if (viewport.evaluate().isEmpty) return false;
    final widget = tester.widget<EpubHtmlViewport>(viewport);
    final text = widget.source.text;
    final start = text.lastIndexOf(_quote);
    return text.contains(_publicationSecondHit) &&
        start > text.indexOf(_quote) &&
        widget.highlight == (start: start, end: start + _quote.length);
  });
  await _routeTap(tester, fixture, find.text('返回问答'));
  await fixture.waitFor(
    tester,
    () => find.text(_epubClaim).evaluate().isNotEmpty,
  );
  expect(find.text(_epubQuestion), findsOneWidget);
  expect(sent, [review]);
  expect(await tester.runAsync(managed.readAsBytes), original);
  expect(PerformanceCounters.snapshot()['network.started'], requests);
  debugPrintSynchronously(
    'ZP_PUBLICATION_CORPUS_QUESTION_VERIFIED format=${format.name} cutoff=1 sources=2 cited=2 occurrence=2 returned=true requests=1',
  );
}

Future<void> _choosePublicationCorpus(
  WidgetTester tester,
  MobileAppFixture fixture,
) async {
  await _fillPublicationQuestionField(tester, fixture, '最后读完的章号', '1');
  await _fillPublicationQuestionField(tester, fixture, '检索关键词', 'lantern');
  final search = find.text('检索离线正文');
  await _routeTap(tester, fixture, search);
  await fixture.waitFor(
    tester,
    () => find.text('可检索 1 / 1 章 · 命中 1 章').evaluate().isNotEmpty,
  );
  final first = find.textContaining('第 1 章 ·');
  final second = find.textContaining('第 2 章 ·');
  expect(first, findsOneWidget);
  expect(second, findsNothing);
  await _routeTap(tester, fixture, find.text('整本离线'));
  await _routeTap(tester, fixture, search);
  await fixture.waitFor(
    tester,
    () => find.text('可检索 2 / 2 章 · 命中 2 章').evaluate().isNotEmpty,
  );
  await _routeTap(tester, fixture, first);
  await _routeTap(tester, fixture, second);
  await _routeTap(tester, fixture, find.text('核对问答范围（已选 2 章）'));
}

Uint8List _publicationCorpusFixture(PublicationFormat format) {
  const first = '<p>$_publicationFirstHit</p>';
  const second =
      '<p>$_publicationSecondHit</p>'
      '<p>$_firstParagraph</p><p>$_paragraph</p>';
  return switch (format) {
    PublicationFormat.epub => _fixtureEpub(body: first, ending: second),
    PublicationFormat.azw3 => sampleFragmentedKindle([
      (skeleton: ['<h1>Opening</h1>', ''], fragments: [first]),
      (skeleton: ['<h1>Closing</h1>', ''], fragments: [second]),
    ]),
    PublicationFormat.azw || PublicationFormat.mobi => sampleKindle(
      markup:
          '<html><body><h1>Opening</h1>$first<mbp:pagebreak/>'
          '<h1>Closing</h1>$second</body></html>',
    ),
    _ => throw ArgumentError.value(format),
  };
}

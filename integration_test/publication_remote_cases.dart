part of 'publications_native_test.dart';

Future<void> _redChamberDownload(WidgetTester _) => _withServices((
  services,
) async {
  await _useOnlyBuiltIn(services, gutenbergPublicationSource);
  final module = services.publications;
  final result = await module.discovery
      .search('《红楼梦》', CancellationToken(), maxPages: 1)
      .single;
  expect(result.problem, isNull);
  final work = result.editions.singleWhere(
    (book) => book.page?.path == '/ebooks/24264',
  );
  expect(work.title, '紅樓夢');
  final id = await module.workflow.add(work, PublicationFormat.epub);
  final task = await _taskWhen(
    services,
    id,
    (item) =>
        item.state == AcquisitionState.downloaded ||
        item.state == AcquisitionState.failed,
    timeout: const Duration(minutes: 3),
  );
  expect(task.state, AcquisitionState.downloaded, reason: '${task.problem}');
  final downloaded = module.workflow.transfer.part(id);
  expect(await detectPublicationFormat(downloaded), PublicationFormat.epub);
  debugPrint(
    'Red Chamber transfer ${await downloaded.length()} bytes '
    '${await publicationFileDigest(downloaded, CancellationToken())}',
  );
  await expectLater(
    module.workflow.finish(task),
    throwsA(
      isA<PublicationFailure>().having(
        (failure) => failure.problem,
        'problem',
        PublicationProblem.blocked,
      ),
    ),
  );
  expect((await module.store.task(id))?.problem, PublicationProblem.blocked);
  expect(await module.library.holdings(), isEmpty);
});

Future<PublicationEdition> _obpEpubEdition(AppServices services) async {
  final matches =
      (await services.publications.discovery
              .search('The Classic Short Story', CancellationToken())
              .toList())
          .single;
  expect(matches.problem, isNull);
  final edition = matches.editions.singleWhere(
    (book) => book.page?.path == '/books/10.11647/obp.0039',
  );
  expect(edition.isbn, '9781909254770');
  expect(edition.license, 'CC BY');
  expect(
    edition.candidates.map((copy) => copy.format),
    unorderedEquals([PublicationFormat.pdf, PublicationFormat.epub]),
  );
  return edition;
}

Future<void> _obpDownloadReconnect(WidgetTester tester) => _withServices((
  services,
) async {
  await _useOnlyBuiltIn(services, obpPublicationSource);
  final edition = await _obpEpubEdition(services);
  final module = services.publications;
  debugPrint('Publication reconnect ready ${services.root.path}');
  await _waitForReconnectSignal(services, 'start');
  final id = await module.workflow.add(edition, PublicationFormat.epub);
  final partial = await _taskWhen(
    services,
    id,
    (task) =>
        task.state == AcquisitionState.downloading &&
        task.received > 0 &&
        task.received < _obpEpubBytes,
    timeout: const Duration(seconds: 120),
  );
  expect(partial.total, _obpEpubBytes);
  Future<List<Map<String, Object?>>> checkpoints() => module.store.db.rows(
    'SELECT rowid, start, digest FROM publication_ranges WHERE task=? '
    'ORDER BY start',
    [id],
  );

  final saved = (await checkpoints()).single;
  debugPrint('Publication reconnect cut ${partial.received}/${partial.total}');
  final failed = await _taskWhen(
    services,
    id,
    (task) => task.state == AcquisitionState.failed,
    timeout: const Duration(seconds: 110),
  );
  expect(
    failed.problem,
    anyOf(PublicationProblem.network, PublicationProblem.timeout),
  );
  expect(failed.received, partial.received);
  expect(await checkpoints(), [saved]);
  debugPrint('Publication reconnect retry ${failed.problem?.name}');
  await _waitForReconnectSignal(services, 'online');
  await module.workflow.start(id);
  final resumed = await _taskWhen(
    services,
    id,
    (task) =>
        task.state == AcquisitionState.downloaded ||
        task.state == AcquisitionState.failed,
    afterGeneration: failed.generation,
    timeout: const Duration(seconds: 150),
  );
  expect(
    resumed.state,
    AcquisitionState.downloaded,
    reason: resumed.problem?.label,
  );
  expect(resumed.received, _obpEpubBytes);
  final complete = await checkpoints();
  expect(complete, hasLength(2));
  // A replacement checkpoint would have a different rowid even for the same bytes.
  expect(complete.singleWhere((row) => row['start'] == saved['start']), saved);
  await _verifyDownloadedBook(
    tester,
    services,
    id,
    expectedDigest: _obpEpubDigest,
  );
  await _openPublicationReader(tester, services, edition.title);
  debugPrint(
    'Publication reconnect verified ${partial.received}/${resumed.received}',
  );
});

Future<void> _waitForReconnectSignal(AppServices services, String stage) async {
  final signal = File('${services.root.path}/reconnect-$stage');
  final deadline = DateTime.now().add(const Duration(seconds: 100));
  while (!await signal.exists()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('No emulator signal for publication reconnect: $stage');
    }
    await Future<void>.delayed(const Duration(milliseconds: 150));
  }
}

Future<void> _obpDistributionDownload(WidgetTester tester) => _withServices((
  services,
) async {
  final module = services.publications;
  await _useOnlyBuiltIn(services, obpPublicationSource);
  final browsed =
      (await module.discovery
              .search('', CancellationToken(), maxPages: 1)
              .toList())
          .single;
  expect(browsed.problem, isNull);
  expect(browsed.editions.expand((book) => book.candidates), isNotEmpty);
  final edition = await _obpEpubEdition(services);
  await _fetchAndOpen(
    tester,
    services,
    edition,
    PublicationFormat.epub,
    expectedDigest: _obpEpubDigest,
  );
  await _openPublicationReader(
    tester,
    services,
    edition.title,
    verifyEpub: (reopen) =>
        verifyPublicationEpubAcceptance(tester, services, reopen),
  );
  final pdfMatches =
      (await module.discovery
              .search('978-1-78374-037-6', CancellationToken())
              .toList())
          .single;
  expect(pdfMatches.problem, isNull);
  final pdf = pdfMatches.editions.single;
  expect(pdf.page?.path, '/books/10.11647/obp.0043');
  for (var attempt = 0; attempt < 2; attempt++) {
    await _fetchAndOpen(
      tester,
      services,
      pdf,
      PublicationFormat.pdf,
      expectedDigest:
          '0c0e0b5559787a4a4645102effa9da60ef9344fd34268b4f5ddb8d27aa686e6b',
    );
  }
  await _openPublicationReader(
    tester,
    services,
    pdf.title,
    checkPdfProgress: true,
  );
  expect(
    (await module.library.holdings()).map((book) => book.format),
    unorderedEquals([PublicationFormat.pdf, PublicationFormat.epub]),
  );
});

void _remainingChannelTests() {
  testWidgets(
    'Standard Ebooks discovers releases and downloads a public search result',
    _standardEbooksDownload,
    timeout: const Timeout(Duration(minutes: 4)),
  );
  testWidgets(
    'Open Book Publishers discovers KBART books and filters by ISBN',
    (_) async {
      await _remoteCatalogueDiscovery(obpPublicationSource);
      await _remoteCatalogueSearch(
        obpPublicationSource,
        '978-1-80064-404-5',
        Uri.https('www.openbookpublishers.com', '/books/10.11647/obp.0290'),
      );
    },
  );
  testWidgets(
    'SoBooks discovers entries and filters the public directory',
    (_) => _publicDirectory(sobooksPublicationSource, 'sobooks.cc'),
  );
  testWidgets('BnF SRU discovers and searches public Gallica editions', (
    _,
  ) async {
    await _remoteCatalogueDiscovery(gallicaPublicationSource);
    await _remoteCatalogueSearch(
      gallicaPublicationSource,
      'Dépit amoureux',
      Uri.https('gallica.bnf.fr', '/ark:/12148/bpt6k9688417m'),
    );
  });
}

Future<void> _standardEbooksDownload(WidgetTester tester) =>
    _withServices((services) async {
      final module = services.publications;
      await _useOnlyBuiltIn(services, standardEbooksPublicationSource);
      final discovered =
          (await module.discovery
                  .search('', CancellationToken(), maxPages: 1)
                  .toList())
              .single;
      expect(discovered.problem, isNull);
      expect(discovered.editions.expand((book) => book.candidates), isNotEmpty);
      final matches =
          (await module.discovery
                  .search('Sir Nigel', CancellationToken(), maxPages: 1)
                  .toList())
              .single;
      expect(matches.problem, isNull);
      final edition = matches.editions.singleWhere(
        (book) => book.page?.path == '/ebooks/arthur-conan-doyle/sir-nigel',
      );
      expect(edition.author, 'Arthur Conan Doyle');
      expect(edition.candidates.single.format, PublicationFormat.epub);
      await _fetchAndOpen(
        tester,
        services,
        edition,
        PublicationFormat.epub,
        expectedDigest: null,
      );
      await _openPublicationReader(tester, services, edition.title);
    });

void _channelContinuationTests() {
  testWidgets(
    'Wikisource OPDS discovers, searches, downloads and opens an EPUB',
    _wikisourceDownload,
    timeout: const Timeout(Duration(minutes: 4)),
  );
  testWidgets(
    'Open Logic Project rule example downloads and opens an official PDF',
    _openLogicProjectDownload,
    timeout: const Timeout(Duration(minutes: 4)),
  );
  testWidgets(
    'Treasure Chest discovers books and filters the public index',
    (_) => _publicDirectory(treasurePublicationSource, 'jbiaojerry.github.io'),
  );
  testWidgets(
    'Haodoo discovers and searches the public store catalogue',
    (_) => _publicDirectory(haodooPublicationSource, 'haodoo.org'),
  );
  testWidgets(
    'Mobi Books v2 rule discovers and searches public records',
    (_) => _ruleDirectory(
      mobiPublicationRule,
      '伊势物语',
      Uri.https('www.mobitushu.cn', '/wenxue/28857.html'),
    ),
  );
  if (Platform.isAndroid) _androidTests();
}

Future<void> _ruleDirectory(
  Map<String, Object?> rule,
  String query,
  Uri page,
) => _withServices((services) async {
  final discovery = services.publications.discovery;
  await discovery.saveConfig(jsonEncode(rule));
  final source = (await discovery.sources())
      .singleWhere((item) => item.source.name == rule['name'])
      .source;
  await discovery.setEnabled(source, true);
  final discovered =
      (await discovery.search('', CancellationToken()).toList()).single;
  expect(discovered.problem, isNull);
  expect(discovered.editions, isNotEmpty);
  final matched =
      (await discovery.search(query, CancellationToken()).toList()).single;
  expect(matched.problem, isNull);
  expect(matched.editions.map((book) => book.page), contains(page));
  expect(
    [
      ...discovered.editions,
      ...matched.editions,
    ].expand((book) => book.candidates),
    isEmpty,
  );
});

Future<void> _wikisourceDownload(WidgetTester tester) =>
    _withServices((services) async {
      final module = services.publications;
      await _useOnlyBuiltIn(services, wikisourcePublicationSource);
      final discovered =
          (await module.discovery
                  .search('', CancellationToken(), maxPages: 1)
                  .toList())
              .single;
      expect(discovered.problem, isNull);
      expect(discovered.editions, isNotEmpty);
      final matches =
          (await module.discovery
                  .search('Charles Francis Adams', CancellationToken())
                  .toList())
              .single;
      expect(matches.problem, isNull);
      final edition = matches.editions.singleWhere(
        (book) => book.page?.pathSegments.last == "'Tis_Sixty_Years_Since",
      );
      expect(edition.edition, '1913');
      expect(edition.candidates.single.format, PublicationFormat.epub);
      await _fetchAndOpen(
        tester,
        services,
        edition,
        PublicationFormat.epub,
        expectedDigest: null,
      );
      await _openPublicationReader(tester, services, edition.title);
    });

Future<void> _officialDownload(
  WidgetTester tester,
  String query,
  PublicationFormat format,
  String digest,
) => _withServices((services) async {
  final module = services.publications;
  await module.workflow.initialize();
  if (_authorOnline && !_online) {
    final source = (await module.discovery.sources())
        .singleWhere((status) => status.source.id == 'open-textbooks')
        .source;
    await module.discovery.setEnabled(source, true);
    await module.discovery.check(source);
  }
  final editions = <PublicationEdition>[];
  final problems = <String>[];
  await for (final update in module.discovery.search(
    query,
    CancellationToken(),
  )) {
    if (update.problem case final error?) {
      problems.add('${update.source.id}: ${error.name}');
    }
    editions.addAll(update.editions);
  }
  final matching = editions.where(
    (item) => item.candidates.any(
      (candidate) =>
          candidate.format == format &&
          (candidate.digest == digest || candidate.digest == null),
    ),
  );
  expect(matching, isNotEmpty, reason: 'Sources for $query: $problems');
  await _fetchAndOpen(
    tester,
    services,
    matching.first,
    format,
    expectedDigest: digest,
  );
});

Future<void> _archiveGutenbergDownload(
  WidgetTester tester, {
  String expectedDigest =
      'c9b33c2c4826ba8666fbd6ecfca98ba65eee3a629e75cb030b1100ca884df2c3',
}) => _withServices((services) async {
  final module = services.publications;
  await module.workflow.initialize();
  final sources = await module.discovery.sources();
  for (final status in sources) {
    if (status.enabled) await module.discovery.setEnabled(status.source, false);
  }
  final source = sources
      .singleWhere((status) => status.source.id == 'internet-archive-gutenberg')
      .source;
  await module.discovery.setEnabled(source, true);
  const title = archiveFixtureTitle;
  final results = await module.discovery
      .search(title, CancellationToken(), maxPages: 1)
      .toList();
  if (results.single.problem != null) {
    await ArchiveGutenbergCatalogue(
      module.discovery.http,
    ).search(title, CancellationToken(), maxPages: 1, allowed: (_) => true);
  }
  expect(results.single.problem, isNull);
  final edition = results.single.editions.singleWhere(
    (item) => item.page?.path == '/details/$archiveFixtureId',
  );
  await _fetchAndOpen(
    tester,
    services,
    edition,
    PublicationFormat.epub,
    expectedDigest: expectedDigest,
  );
  await tester.pumpWidget(_publicationApp(services));
  await _until(tester, () => find.text('书库').evaluate().isNotEmpty);
  await tester.tap(find.text('书库'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(edition.title).first);
  await _until(tester, () => find.byTooltip('阅读菜单').evaluate().isNotEmpty);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
});

Future<void> _shugeDownload(WidgetTester tester) => _withServices((
  services,
) async {
  final module = services.publications;
  await module.workflow.initialize();
  final sources = await module.discovery.sources();
  for (final status in sources) {
    if (status.enabled) await module.discovery.setEnabled(status.source, false);
  }
  final source = sources
      .singleWhere((status) => status.source.id == 'shuge-open')
      .source;
  await module.discovery.setEnabled(source, true);
  final browsed = await module.discovery
      .search('', CancellationToken(), maxPages: 1)
      .toList();
  expect(browsed.single.problem, isNull);
  expect(browsed.single.editions, isNotEmpty);
  final matches = await module.discovery
      .search('鲁班木经匠家镜', CancellationToken(), maxPages: 1)
      .toList();
  expect(matches.single.problem, isNull);
  final edition = matches.single.editions.singleWhere(
    (edition) =>
        edition.candidates.any((candidate) => candidate.fileId == 'SJ00000771'),
  );
  expect(edition.license, 'CC BY 4.0');
  expect(edition.candidates.single.bytes, 56834720);
  await _fetchAndOpen(
    tester,
    services,
    edition,
    PublicationFormat.pdf,
    expectedDigest:
        'bfadba08c2314f05b76d56f6b4953ff7ba5d0dc9f4ff4044e204eaa027017183',
    expectedText: false,
    downloadTimeout: const Duration(minutes: 4),
  );
});

Future<void> _useOnlyBuiltIn(AppServices services, String sourceId) async {
  final module = services.publications;
  await module.workflow.initialize();
  final sources = await module.discovery.sources();
  for (final status in sources) {
    final enabled = status.source.id == sourceId;
    if (enabled != status.enabled) {
      await module.discovery.setEnabled(status.source, enabled);
    }
  }
}

Future<void> _openStaxDownload(WidgetTester tester) => _withServices((
  services,
) async {
  final module = services.publications;
  await _useOnlyBuiltIn(services, openStaxSource);
  final browsed = await module.discovery
      .search('', CancellationToken(), maxPages: 1)
      .toList();
  expect(browsed.single.problem, isNull);
  expect(browsed.single.editions, isNotEmpty);
  final matches = await module.discovery
      .search('979-8-90095-013-6', CancellationToken())
      .toList();
  expect(matches.single.problem, isNull);
  final edition = matches.single.editions.single;
  expect(edition.title, 'Business Law I Essentials 2e');
  expect(edition.license, 'CC BY-NC-SA 4.0');
  expect(edition.candidates.single.link.host, 'assets.openstax.org');
  final authors = await module.discovery
      .search('Mirande Valbrune', CancellationToken())
      .toList();
  expect(authors.single.editions.map((item) => item.id), contains(edition.id));
  await _fetchAndOpen(
    tester,
    services,
    edition,
    PublicationFormat.pdf,
    expectedDigest:
        '6e7b5db71416d923ae0007154edad4288c98f8efcb2f93870fb6e4ab31baad4f',
  );
});

Future<void> _tadokuDownload(WidgetTester tester) =>
    _withServices((services) async {
      final module = services.publications;
      await _useOnlyBuiltIn(services, tadokuSource);
      final browsed = await module.discovery
          .search('', CancellationToken(), maxPages: 1)
          .toList();
      expect(browsed.single.problem, isNull);
      expect(browsed.single.editions, isNotEmpty);
      final matches = await module.discovery
          .search('花と色', CancellationToken(), maxPages: 1)
          .toList();
      expect(matches.single.problem, isNull);
      final edition = matches.single.editions.singleWhere(
        (item) => item.page?.path == '/japanese/book/2746/',
      );
      expect(edition.license, 'CC BY-NC-ND 4.0');
      expect(
        edition.candidates.single.link.path,
        endsWith('w0001e-hanatoiro-v2.pdf'),
      );
      await _fetchAndOpen(
        tester,
        services,
        edition,
        PublicationFormat.pdf,
        expectedDigest:
            '5896fa9a4e6af50bb01c222352c4469863bde5fed83c424a9423ddd5008f412a',
      );
    });

Future<void> _publicDirectory(String id, String host) => _withServices((
  services,
) async {
  final discovery = services.publications.discovery;
  await _useOnlyBuiltIn(services, id);
  final browsed = await discovery
      .search('', CancellationToken(), maxPages: 1)
      .toList();
  expect(browsed.single.problem, isNull);
  final edition = browsed.single.editions.first;
  expect(edition.page?.host, host);
  expect(browsed.single.editions.expand((item) => item.candidates), isEmpty);
  final matches = await discovery
      .search(edition.title, CancellationToken(), maxPages: 1)
      .toList();
  expect(matches.single.problem, isNull);
  expect(matches.single.editions.map((item) => item.id), contains(edition.id));
  expect(matches.single.editions.expand((item) => item.candidates), isEmpty);
});

Future<void> _remoteCatalogueDiscovery(String source) => _withServices((
  services,
) async {
  final discovery = services.publications.discovery;
  await _useOnlyBuiltIn(services, source);
  final browsed = await discovery
      .search('', CancellationToken(), maxPages: 1)
      .toList();
  expect(browsed.single.problem, isNull);
  expect(browsed.single.editions, isNotEmpty);
  expect(browsed.single.editions.expand((item) => item.candidates), isEmpty);
});

Future<void> _remoteCatalogueSearch(String source, String query, Uri page) =>
    _withServices((services) async {
      final discovery = services.publications.discovery;
      await _useOnlyBuiltIn(services, source);
      final matches = await discovery
          .search(query, CancellationToken(), maxPages: 1)
          .toList();
      expect(matches.single.problem, isNull);
      expect(matches.single.editions.map((item) => item.page), contains(page));
      expect(
        matches.single.editions.expand((item) => item.candidates),
        isEmpty,
      );
    });

Future<void> _openLogicProjectDownload(WidgetTester tester) =>
    _withServices((services) async {
      final module = services.publications;
      await module.workflow.initialize();
      final name = openLogicProjectRule['name'] as String;
      await module.discovery.saveConfig(jsonEncode(openLogicProjectRule));
      final source = (await module.discovery.sources())
          .singleWhere((item) => item.source.name == name)
          .source;
      expect(source.toSpec()['version'], 2);
      await module.discovery.setEnabled(source, true);
      final discoveries = await module.discovery
          .search('', CancellationToken(), maxPages: 1)
          .toList();
      expect(discoveries.single.problem, isNull);
      expect(discoveries.single.editions.length, greaterThanOrEqualTo(6));
      debugPrint('Open Logic Project catalogue returned six official editions');
      final matches = await module.discovery
          .search('Set Theory: An Open Introduction', CancellationToken())
          .toList();
      expect(matches.single.problem, isNull);
      final edition = matches.single.editions.single;
      expect(
        edition.candidates.single.link,
        Uri.https('st.openlogicproject.org', '/settheory-screen.pdf'),
      );
      await _fetchAndOpen(
        tester,
        services,
        edition,
        PublicationFormat.pdf,
        expectedDigest: null,
      );
    });

Future<void> _greenTeaPressDownload(WidgetTester tester) => _withServices((
  services,
) async {
  final module = services.publications;
  await module.workflow.initialize();
  final raw = jsonEncode(greenTeaPressRule);
  await module.discovery.saveConfig(raw);
  final source = (await module.discovery.sources())
      .singleWhere(
        (item) => item.source.name == 'Green Tea Press · Think Python 2e',
      )
      .source;
  expect(source.toSpec()['version'], 2);
  await module.discovery.setEnabled(source, true);
  final updates = await module.discovery
      .search('Think Python', CancellationToken(), maxPages: 1)
      .toList();
  final result = updates.singleWhere((item) => item.source.id == source.id);
  expect(result.problem, isNull);
  final edition = result.editions.singleWhere(
    (item) => item.title.startsWith('Think Python'),
  );
  final candidate = edition.candidates.single;
  expect(candidate.link.host, 'greenteapress.com');
  expect(candidate.link.path, '/thinkpython2/thinkpython2.pdf');
  const expected =
      '6033000bac3f9268ad75ee041bf8e5d9a3bc8a33bb156399cbd014918cb59f94';
  await _fetchAndOpen(
    tester,
    services,
    edition,
    PublicationFormat.pdf,
    expectedDigest: expected,
  );
  await tester.pumpWidget(_publicationApp(services));
  await _until(tester, () => find.text('书库').evaluate().isNotEmpty);
  await tester.tap(find.text('书库'));
  await tester.pumpAndSettle();
  await tester.tap(find.text(edition.title).first);
  await _until(tester, () => find.byType(RichReaderPage).evaluate().isNotEmpty);
  await _until(tester, () => find.byTooltip('阅读菜单').evaluate().isNotEmpty);
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
});

Future<void> _catalogueShare(WidgetTester tester, _CatalogueSample sample) =>
    _withServices((services) async {
      final module = services.publications;
      await module.discovery.saveConfig(
        jsonEncode({
          'version': 1,
          'kind': 'htmlSearch',
          'name': 'Shuge QA',
          'endpoint': 'https://www.shuge.org/meet/topic/${sample.topic}/',
          'hosts': ['pan.quark.cn'],
          'rows': 'html',
          'queryParameter': 'zp_query',
          'pageParameter': 'zp_page',
          'field': {
            'title': 'title',
            'pdf': '.post-${sample.post} .bbp-reply-content',
          },
        }),
      );
      final source = (await module.discovery.sources())
          .singleWhere((item) => item.source.configurable)
          .source;
      await module.discovery.setEnabled(source, true);
      final editions = await module.discovery
          .search(sample.query, CancellationToken())
          .expand((update) => update.editions)
          .toList();
      final edition = editions.single;
      expect(
        edition.candidates.single.link,
        Uri.https('pan.quark.cn', sample.sharePath),
      );
      final cancelled = await module.workflow.acquireFromCatalog(
        edition,
        PublicationFormat.pdf,
        (_) async => null,
      );
      expect(cancelled, isNull);
      expect(await module.store.tasks(), isEmpty);
      final id = (await module.workflow.acquireFromCatalog(
        edition,
        PublicationFormat.pdf,
        (candidate) async {
          final access = candidate.publishedAccess!;
          expect(access.code, isNotNull);
          expect(access.needsConfirmation, isFalse);
          final files = await module.workflow.inspectSourceShare(
            candidate,
            access.code,
            CancellationToken(),
          );
          expect(await module.store.tasks(), isEmpty);
          return (
            file: files.singleWhere((file) => file.bytes == sample.bytes),
            code: access.code,
          );
        },
      ))!;
      final task = (await module.store.task(id))!;
      expect(task.candidate.fileId, isNotNull);
      expect(task.candidate.sharedFileName, isNotEmpty);
      expect(task.candidate.link.hasQuery, isFalse);
      await _verifyDownloadedBook(
        tester,
        services,
        id,
        expectedDigest: sample.digest,
        expectedText: false,
        downloadTimeout: const Duration(minutes: 3),
      );
    });

Future<void> _publicShareDownload(
  WidgetTester tester,
  String share,
  PublicationFormat format,
  int expectedBytes,
  String digest, {
  String? shareCode,
  bool expectedText = true,
  Duration downloadTimeout = _downloadTimeout,
}) => _withServices((services) async {
  final module = services.publications;
  final link = Uri.parse(share);
  await module.workflow.initialize();
  if (shareCode != null) {
    await expectLater(
      module.shares.inspect(link, null, CancellationToken()),
      throwsA(
        isA<PublicationFailure>().having(
          (error) => error.problem,
          'problem',
          PublicationProblem.shareCode,
        ),
      ),
    );
  }
  final files = await module.shares.inspect(
    link,
    shareCode,
    CancellationToken(),
  );
  final matching =
      files
          .where(
            (file) =>
                file.format == format &&
                (expectedBytes == 0 || file.bytes == expectedBytes) &&
                module.library.policy.textAllowed(file.name),
          )
          .toList()
        ..sort((a, b) => a.bytes!.compareTo(b.bytes!));
  expect(matching, isNotEmpty);
  final file = matching.first;
  final id = await module.workflow.addSharedFile(link, file, code: shareCode);
  expect((await module.store.task(id))?.candidate.sharedFileName, file.name);
  await _verifyDownloadedBook(
    tester,
    services,
    id,
    expectedDigest: digest.isEmpty ? null : digest,
    expectedText: expectedText,
    downloadTimeout: downloadTimeout,
  );
});

Future<void> _fetchAndOpen(
  WidgetTester tester,
  AppServices services,
  PublicationEdition edition,
  PublicationFormat format, {
  required String? expectedDigest,
  String? shareCode,
  bool expectedText = true,
  Duration downloadTimeout = _downloadTimeout,
}) async {
  final module = services.publications;
  final id = await module.workflow.add(edition, format, shareCode: shareCode);
  await _verifyDownloadedBook(
    tester,
    services,
    id,
    expectedDigest: expectedDigest,
    expectedText: expectedText,
    downloadTimeout: downloadTimeout,
  );
}

Future<void> _verifyDownloadedBook(
  WidgetTester tester,
  AppServices services,
  String id, {
  required String? expectedDigest,
  bool expectedText = true,
  Duration downloadTimeout = _downloadTimeout,
}) async {
  final module = services.publications;
  final task = await _downloaded(
    tester,
    services,
    id,
    timeout: downloadTimeout,
  );
  final format = task.candidate.format;
  expect(task.state, AcquisitionState.downloaded, reason: task.problem?.label);
  final digest = await publicationFileDigest(
    module.workflow.transfer.part(id),
    CancellationToken(),
  );
  if (expectedDigest != null) expect(digest, expectedDigest);
  await module.workflow.finish(task);
  expect((await module.store.task(id))?.state, AcquisitionState.complete);
  final holding = (await module.library.holdings()).singleWhere(
    (item) => item.digest == digest,
  );
  final opened = await module.library.open(holding, CancellationToken());
  try {
    expect(opened.admission.chapters, isNotEmpty);
    expect(opened.admission.hasText, expectedText);
    if (format == PublicationFormat.pdf) {
      final pdf = await PdfDocument.openFile(opened.file.path);
      try {
        final image = await pdf.pages.first.render(width: 300, height: 300);
        expect(image, isNotNull);
        image?.dispose();
      } finally {
        await pdf.dispose();
      }
    }
  } finally {
    await module.space.unlease(opened.lease);
  }
  debugPrint(
    'Publication ${Platform.operatingSystem} ${task.candidate.link.host} '
    '$format ${task.received} $digest ${opened.admission.chapters.length} sections',
  );
}

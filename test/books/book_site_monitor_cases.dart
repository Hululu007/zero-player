part of 'book_site_checks_test.dart';

void _monitorLifecycleTests() {
  test(
    'repository revokes site checks without restricting publication policy',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final entries = await fixture.add([
        _source('one', 'module-disabled.example'),
      ]);
      final books = fixture.services.books;
      final local = Book(
        'local',
        BookKind.text,
        '本地图书',
        '作者',
        Uri.parse('file:///book.epub'),
      );
      expect(books.bookAllowed(local), isTrue);
      final started = Completer<void>();
      final checks = BookSiteChecks(
        books,
        inspect: (_, token) async {
          final cancelled = Completer<void>();
          final unsubscribe = token.listen(cancelled.complete);
          started.complete();
          try {
            await cancelled.future;
            token.check();
            return const BookSiteInspection(BookSiteFinding.sampled);
          } finally {
            unsubscribe();
          }
        },
      );
      final cancelled = expectLater(
        checks.run(entries, CancellationToken()),
        throwsA(isA<RequestCancelled>()),
      );
      await started.future.timeout(const Duration(seconds: 5));
      books.setActiveKinds({BookKind.audio});
      expect(books.kindAllowed(BookKind.text), isFalse);
      expect(books.kindAllowed(BookKind.audio), isTrue);
      expect(books.bookAllowed(local), isFalse);
      expect(books.localBookPolicyAllowed(local), isTrue);
      expect(books.qidian.allowed, isFalse);
      expect(await books.sources(BookKind.text), isEmpty);
      await cancelled;
      books.setActiveKinds({BookKind.text, BookKind.audio});
      expect(books.bookAllowed(local), isTrue);
      expect(
        (await books.sources(BookKind.text)).map((entry) => entry.source.id),
        contains(entries.single.source.id),
      );
    },
  );

  _moduleScopeTests();
  _autoCheckTests();
  _suspensionTests();
}

void _moduleScopeTests() {
  test('module scope revokes removed kinds and fences new scans', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    await fixture.add([
      _source('one', 'module-scope.example'),
      _source('audio', 'module-scope-audio.example', kind: BookKind.audio),
    ]);
    await fixture.services.settings.update({
      'backgroundProbe': true,
      'bookSiteAutoCheck': true,
    });
    final started = Completer<void>();
    final inspected = <BookKind>[];
    var hold = true;
    final monitor = BookSiteMonitor(
      BookSiteChecks(
        fixture.services.books,
        inspect: (source, token) async {
          inspected.add(source.kind);
          if (hold) {
            final cancelled = Completer<void>();
            final unsubscribe = token.listen(cancelled.complete);
            if (!started.isCompleted) started.complete();
            try {
              await cancelled.future;
              token.check();
            } finally {
              unsubscribe();
            }
          }
          return const BookSiteInspection(BookSiteFinding.sampled);
        },
      ),
      fixture.services.settings,
      activeKinds: {BookKind.text},
      startDelay: const Duration(hours: 1),
    );
    addTearDown(monitor.close);
    monitor.start();
    final running = monitor.check();
    await started.future.timeout(const Duration(seconds: 5));
    await monitor.setActiveKinds({});
    await running;
    expect(inspected, everyElement(BookKind.text));
    inspected.clear();
    hold = false;
    await monitor.check();
    expect(inspected, isEmpty);
    await expectLater(
      monitor.whileManual(
        CancellationToken(),
        () async {},
        kind: BookKind.text,
      ),
      throwsFormatException,
    );

    await monitor.setActiveKinds({BookKind.audio});
    await monitor.check();
    expect(inspected, isNotEmpty);
    expect(inspected, everyElement(BookKind.audio));
    final manualStarted = Completer<void>();
    final manualToken = CancellationToken();
    final manual = monitor.whileManual(manualToken, () async {
      final cancelled = Completer<void>();
      final unsubscribe = manualToken.listen(cancelled.complete);
      manualStarted.complete();
      try {
        await cancelled.future;
      } finally {
        unsubscribe();
      }
    }, kind: BookKind.audio);
    final stopped = expectLater(manual, throwsA(isA<RequestCancelled>()));
    await manualStarted.future;
    await monitor.setActiveKinds({BookKind.text});
    await stopped;
    inspected.clear();
    await monitor.check();
    expect(inspected, isNotEmpty);
    expect(inspected, everyElement(BookKind.text));
  });
}

void _autoCheckTests() {
  test(
    'independent auto-check switch and management leases suspend sampling',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      await fixture.add([_source('one', 'management-pause.example')]);
      var inspected = 0;
      final checks = BookSiteChecks(
        fixture.services.books,
        inspect: (_, _) async {
          inspected++;
          return const BookSiteInspection(BookSiteFinding.sampled);
        },
      );
      final monitor = BookSiteMonitor(
        checks,
        fixture.services.settings,
        startDelay: const Duration(hours: 1),
      );
      addTearDown(monitor.close);
      monitor.start();
      expect(fixture.services.settings.value.bookSiteAutoCheck, isFalse);
      await monitor.check();
      expect(inspected, 0);
      await fixture.services.settings.update({
        'backgroundProbe': true,
        'bookSiteAutoCheck': true,
      });
      final releaseFirst = monitor.pauseForManagement();
      final releaseSecond = monitor.pauseForManagement();
      await monitor.check();
      releaseFirst();
      releaseFirst();
      await monitor.check();
      expect(inspected, 0);
      releaseSecond();
      await monitor.check();
      expect(inspected, greaterThan(0));
    },
  );

  test('monitor close cancels and waits for manual work', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final checks = BookSiteChecks(fixture.services.books);
    final monitor = BookSiteMonitor(
      checks,
      fixture.services.settings,
      startDelay: const Duration(hours: 1),
    );
    monitor.start();
    final token = CancellationToken();
    final started = Completer<void>();
    final operation = monitor.whileManual(token, () async {
      started.complete();
      final stopped = Completer<void>();
      final unlink = token.listen(() => stopped.complete());
      try {
        await stopped.future;
        token.check();
      } finally {
        unlink();
      }
    });
    await started.future;
    final closing = monitor.close();
    await expectLater(operation, throwsA(isA<RequestCancelled>()));
    await closing;
  });
}

void _suspensionTests() {
  test(
    'source-risk suspension cancels manual checks even before monitor start',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final checks = BookSiteChecks(fixture.services.books);
      final monitor = BookSiteMonitor(checks, fixture.services.settings);
      addTearDown(monitor.close);
      final token = CancellationToken();
      final started = Completer<void>();
      final operation = monitor.whileManual(token, () async {
        final stopped = Completer<void>();
        final unlink = token.listen(() => stopped.complete());
        started.complete();
        try {
          await stopped.future;
          token.check();
        } finally {
          unlink();
        }
      });
      await started.future;
      final cancelled = expectLater(
        operation,
        throwsA(isA<RequestCancelled>()),
      );
      fixture.services.books.suspendSourceRisks();
      await cancelled;
      await fixture.services.books.resumeSourceRisks();
    },
  );

  test(
    'background monitor cancellation waits for in-flight transport',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      await fixture.add([_source('one', 'background.example')]);
      final started = Completer<void>();
      final checks = BookSiteChecks(
        fixture.services.books,
        inspect: (source, token) async {
          if (!started.isCompleted) started.complete();
          final stopped = Completer<void>();
          final unlink = token.listen(() => stopped.complete());
          try {
            await stopped.future;
            token.check();
            return const BookSiteInspection(BookSiteFinding.sampled);
          } finally {
            unlink();
          }
        },
      );
      final monitor = BookSiteMonitor(
        checks,
        fixture.services.settings,
        startDelay: const Duration(hours: 1),
      );
      await fixture.services.settings.update({
        'backgroundProbe': true,
        'bookSiteAutoCheck': true,
      });
      monitor.start();
      final running = monitor.check();
      await started.future;
      await monitor.close();
      await running;
    },
  );
}

void _monitorPolicyTests() {
  test('changing adult filtering cancels a running background check', () async {
    final fixture = await _Fixture.create(adultVerified: true);
    addTearDown(fixture.close);
    await fixture.services.settings.update({'filterAdult': false});
    final source = _source('one', 'filter-change.example');
    await fixture.add([source]);
    final started = Completer<void>();
    final checks = BookSiteChecks(
      fixture.services.books,
      inspect: (source, token) async {
        if (!started.isCompleted) started.complete();
        final stopped = Completer<void>();
        final unlink = token.listen(() => stopped.complete());
        try {
          await stopped.future;
          token.check();
          return const BookSiteInspection(BookSiteFinding.sampled);
        } finally {
          unlink();
        }
      },
    );
    final monitor = BookSiteMonitor(
      checks,
      fixture.services.settings,
      startDelay: const Duration(hours: 1),
    );
    await fixture.services.settings.update({
      'backgroundProbe': true,
      'bookSiteAutoCheck': true,
    });
    monitor.start();
    final running = monitor.check();
    await started.future;
    await fixture.services.settings.update({'filterAdult': true});
    await running;
    expect(
      await fixture.services.books.store.read('books_site_check:${source.id}'),
      isNull,
    );
    await monitor.close();
  });
}

void _monitorRetryTests() {
  test(
    'subscription A to B to A rechecks the host and retains older clues',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final repo = fixture.services.books;
      final original = BookSource.fromJson({
        'name': '订阅规则',
        'kind': 'text',
        'format': 'html',
        'url': 'https://subscription-history.example/',
        'sourceKey': 'fixture:subscription-history',
        'legado': {
          'search': '/search?q={{key}}',
          'rules': {'content': '.original@text'},
        },
      });
      final subscription = Uri.parse('https://subscription.example/list');
      final added = await repo.importSources([
        original,
      ], subscription: subscription);
      expect(added.added, 1);
      await repo.saveSource(original, {'enabled': true});
      for (final kind in BookKind.values) {
        final others = (await repo.sources(kind, enabledOnly: true))
            .where((entry) => entry.source.id != original.id)
            .map((entry) => entry.source.id)
            .toSet();
        await repo.setSourcesEnabled(kind, others, false);
      }
      var calls = 0;
      final checks = BookSiteChecks(
        repo,
        inspect: (source, _) async {
          calls++;
          return calls == 1
              ? inspectBookSiteHtml(
                  source.endpoint,
                  "<script>location.href='https://other.example/';</script>",
                )
              : const BookSiteInspection(BookSiteFinding.timeout);
        },
      );
      final monitor = BookSiteMonitor(
        checks,
        fixture.services.settings,
        startDelay: const Duration(hours: 1),
        interval: const Duration(hours: 1),
      );
      addTearDown(monitor.close);
      await fixture.services.settings.update({
        'backgroundProbe': true,
        'bookSiteAutoCheck': true,
      });
      monitor.start();
      await monitor.check().timeout(const Duration(seconds: 10));
      final key = 'books_site_check:${original.id}';
      final first = BookSiteCheck.fromJson(
        await repo.store.read(key),
        original,
      )!;
      expect(first.pendingScriptClues, hasLength(1));

      final revised = BookSource.fromJson({
        ...original.toJson(),
        'legado': {
          ...original.legado!.toJson(),
          'rules': {...original.legado!.rules, 'content': '.revised@text'},
        },
      });
      expect(revised.id, original.id);
      final update = await repo.importSources([
        revised,
      ], subscription: subscription);
      expect(update.updated, 1);
      final restored = await repo.importSources([
        original,
      ], subscription: subscription);
      expect(restored.updated, 1);
      final entries = await repo.sources(BookKind.text, enabledOnly: true);
      final stale = (await checks.load(entries))[original.id]!;
      expect(stale.inspection.finding, BookSiteFinding.sourceChanged);
      expect(stale.isDue(DateTime.now()), isTrue);
      expect(stale.historicalScriptClues, first.pendingScriptClues);
      await monitor.check().timeout(const Duration(seconds: 10));
      final failed = BookSiteCheck.fromJson(
        await repo.store.read(key),
        original,
      )!;
      expect(calls, 2);
      expect(failed.inspection.finding, BookSiteFinding.timeout);
      expect(failed.consecutiveFailures, 1);
      expect(failed.historicalScriptClues, first.pendingScriptClues);
    },
  );

  _legacySamplesTests();
  _failureSchedulingTests();
  _monitorRetriesTests();
}

void _legacySamplesTests() {
  test(
    'legacy successful samples are revisited without bypassing retry backoff',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final repo = fixture.services.books;
      final oldSample = _source('old-sample', 'old-sample.example');
      final oldTimeout = _source('old-timeout', 'old-timeout.example');
      await fixture.add([oldSample, oldTimeout]);
      final ids = {oldSample.id, oldTimeout.id};
      for (final kind in BookKind.values) {
        final others = (await repo.sources(kind, enabledOnly: true))
            .where((entry) => !ids.contains(entry.source.id))
            .map((entry) => entry.source.id)
            .toSet();
        await repo.setSourcesEnabled(kind, others, false);
      }
      // Isolate the older script-review format after the new source-version
      // observation has already been established by a real local check.
      await fixture.primeSiteChecks([oldSample, oldTimeout]);
      final now = DateTime.now();
      for (final source in [oldSample, oldTimeout]) {
        final finding = source.id == oldSample.id
            ? BookSiteFinding.sampled
            : BookSiteFinding.timeout;
        final record = BookSiteCheck(
          BookSiteInspection(finding),
          now,
          bookSourceCheckFingerprint(source),
          siteRevision: await repo.store.siteRevisions.get(source.id),
        ).toJson()..remove('scriptReview');
        await repo.store.write('books_site_check:${source.id}', record);
      }
      final requested = <String>[];
      final monitor = BookSiteMonitor(
        BookSiteChecks(
          repo,
          inspect: (source, _) async {
            requested.add(source.id);
            return inspectBookSiteHtml(
              source.endpoint,
              "<script>location.href='https://other.example/';</script>",
            );
          },
        ),
        fixture.services.settings,
        startDelay: const Duration(hours: 1),
        interval: const Duration(hours: 1),
      );
      addTearDown(monitor.close);
      await fixture.services.settings.update({
        'backgroundProbe': true,
        'bookSiteAutoCheck': true,
      });
      monitor.start();
      await monitor.check().timeout(const Duration(seconds: 10));
      await monitor.check().timeout(const Duration(seconds: 10));
      expect(requested, [oldSample.id]);
      final migrated = BookSiteCheck.fromJson(
        await repo.store.read('books_site_check:${oldSample.id}'),
        oldSample,
      )!;
      expect(migrated.inspection.scriptReview.hasClues, isTrue);
      expect(migrated.legacyScriptReviewMissing, isFalse);
      expect(await repo.riskStore.get(oldSample.id), isNull);
    },
  );
}

void _failureSchedulingTests() {
  test(
    'due failures do not starve older samples and a recovered host is blocked',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final repo = fixture.services.books;
      final failing = List.generate(
        25,
        (i) => _source('retry-$i', 'retry-$i.example'),
      );
      final normal = _source('normal-due', 'normal-due.example');
      final sources = [...failing, normal];
      await fixture.add(sources);
      final ids = sources.map((source) => source.id).toSet();
      for (final kind in BookKind.values) {
        final others = (await repo.sources(kind, enabledOnly: true))
            .where((entry) => !ids.contains(entry.source.id))
            .map((entry) => entry.source.id)
            .toSet();
        await repo.setSourcesEnabled(kind, others, false);
      }
      await fixture.primeSiteChecks(sources);
      final now = DateTime.now();
      for (final source in failing) {
        await repo.store.write(
          'books_site_check:${source.id}',
          BookSiteCheck(
            const BookSiteInspection(BookSiteFinding.timeout),
            now.subtract(const Duration(minutes: 31)),
            bookSourceCheckFingerprint(source),
            consecutiveFailures: 1,
            siteRevision: await repo.store.siteRevisions.get(source.id),
          ).toJson(),
        );
      }
      await repo.store.write(
        'books_site_check:${normal.id}',
        BookSiteCheck(
          const BookSiteInspection(BookSiteFinding.sampled),
          now.subtract(const Duration(days: 8)),
          bookSourceCheckFingerprint(normal),
          siteRevision: await repo.store.siteRevisions.get(normal.id),
        ).toJson(),
      );
      final requested = <String>[];
      var recovered = false;
      final monitor = BookSiteMonitor(
        BookSiteChecks(
          repo,
          inspect: (source, _) async {
            requested.add(source.id);
            if (source.id == normal.id) {
              return const BookSiteInspection(BookSiteFinding.sampled);
            }
            if (source.id == failing.first.id && recovered) {
              return const BookSiteInspection(
                BookSiteFinding.gamblingClue,
                gamblingRisk: true,
              );
            }
            return const BookSiteInspection(BookSiteFinding.timeout);
          },
        ),
        fixture.services.settings,
        startDelay: const Duration(hours: 1),
        interval: const Duration(hours: 1),
      );
      addTearDown(monitor.close);
      await fixture.services.settings.update({
        'backgroundProbe': true,
        'bookSiteAutoCheck': true,
      });
      monitor.start();
      await monitor.check().timeout(const Duration(seconds: 10));
      expect(requested, hasLength(20));
      expect(requested, contains(normal.id));
      await monitor.check().timeout(const Duration(seconds: 10));
      expect(requested, hasLength(26));
      expect(requested.toSet(), ids);

      final raw = await repo.store.read('books_site_check:${failing.first.id}');
      final failed = BookSiteCheck.fromJson(raw, failing.first)!;
      expect(failed.consecutiveFailures, 2);
      expect(failed.needsRetry, isTrue);
      await repo.store.write('books_site_check:${failing.first.id}', {
        ...failed.toJson(),
        'checkedAt': now
            .subtract(const Duration(hours: 2))
            .millisecondsSinceEpoch,
      });
      recovered = true;
      await monitor.check().timeout(const Duration(seconds: 10));
      expect((await repo.riskStore.get(failing.first.id))!.quarantined, isTrue);
    },
  );
}

void _monitorRetriesTests() {
  test(
    'ordinary monitor retries a clue with redirect and keeps strong risk',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final repo = fixture.services.books;
      final source = _source('mixed-redirect', 'mixed-redirect.example');
      await fixture.add([source]);
      for (final kind in BookKind.values) {
        final others = (await repo.sources(kind, enabledOnly: true))
            .where((entry) => entry.source.id != source.id)
            .map((entry) => entry.source.id)
            .toSet();
        await repo.setSourcesEnabled(kind, others, false);
      }
      var calls = 0;
      final monitor = BookSiteMonitor(
        BookSiteChecks(
          repo,
          inspect: (entry, _) async {
            calls++;
            return inspectBookSiteHtml(
              entry.endpoint,
              '<meta http-equiv="refresh" content="0;url=https://other.example/">'
              '<p>${calls == 1 ? '在线赌场' : '在线赌场 立即下注'}</p>',
            );
          },
        ),
        fixture.services.settings,
        startDelay: const Duration(hours: 1),
        interval: const Duration(hours: 1),
      );
      addTearDown(monitor.close);
      await fixture.services.settings.update({
        'backgroundProbe': true,
        'bookSiteAutoCheck': true,
      });
      monitor.start();
      await monitor.check().timeout(const Duration(seconds: 10));
      final key = 'books_site_check:${source.id}';
      var check = BookSiteCheck.fromJson(await repo.store.read(key), source)!;
      expect(check.inspection.finding, BookSiteFinding.gamblingClue);
      expect(check.inspection.gamblingRisk, isFalse);
      expect(check.inspection.redirect, BookSiteRedirect.external);
      expect(check.needsRetry, isTrue);
      expect(await repo.riskStore.get(source.id), isNull);
      await repo.store.write(key, {
        ...check.toJson(),
        'checkedAt': DateTime.now()
            .subtract(const Duration(minutes: 31))
            .millisecondsSinceEpoch,
      });
      await monitor.check().timeout(const Duration(seconds: 10));
      expect(calls, 2);
      expect((await repo.riskStore.get(source.id))!.quarantinedHost, isTrue);
      check = BookSiteCheck.fromJson(await repo.store.read(key), source)!;
      expect(check.inspection.gamblingRisk, isTrue);
      expect(check.inspection.redirect, BookSiteRedirect.external);
      expect(check.needsRetry, isTrue);
    },
  );
}

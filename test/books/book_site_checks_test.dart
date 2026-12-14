import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/persistence/installation_metadata.dart';
import 'package:zero_player/features/books/application/book_site_checks.dart';
import 'package:zero_player/features/books/application/book_site_monitor.dart';
import 'package:zero_player/features/books/data/book_site_inspection.dart';
import 'package:zero_player/features/books/data/book_site_revision.dart';
import 'package:zero_player/features/books/data/book_source_risk_store.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/verified_temp_directory.dart';

part 'book_site_monitor_cases.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('web checks use independent manual and background limits', () async {
    final f = await _Fixture.create();
    addTearDown(f.close);
    final entries = await f.add([
      for (int i = 0; i < 4; i++) _source('worker$i', 'worker$i.example'),
    ]);
    final settings = f.services.settings;
    await settings.update({
      'bookParallelism': {
        ...settings.value.bookParallelism.toJson(),
        'sites': 1,
        'autoSites': 2,
      },
    });
    for (final background in [false, true]) {
      var active = 0, peak = 0;
      final checks = BookSiteChecks(
        f.services.books,
        inspect: (_, _) async {
          active++;
          if (active > peak) peak = active;
          await Future<void>.delayed(const Duration(milliseconds: 45));
          active--;
          return const BookSiteInspection(BookSiteFinding.sampled);
        },
      );
      final result = await checks.run(
        entries,
        CancellationToken(),
        background: background,
      );
      expect(result.checked, 4);
      expect(peak, background ? 2 : 1);
    }
  });
  _storedCheckTests();
  _batchRiskTests();
  _batchFailureTests();
  _inFlightInvalidationTests();
  _riskCommitRaceTests();
  _riskRetentionTests();
  _monitorLifecycleTests();
  _monitorPolicyTests();
  _monitorRetryTests();
}

void _riskCommitRaceTests() {
  test('deep DOM fallback keeps an existing adult risk record', () async {
    final fixture = await _Fixture.create(adultVerified: true);
    addTearDown(fixture.close);
    await fixture.services.settings.update({'filterAdult': false});
    final source = _source('deep previous', 'deep-previous.example');
    final entry = (await fixture.add([source])).single;
    final repo = fixture.services.books;
    await repo.markSourceRisk(source, adult: true);
    final page = '${'<div>' * 11000}<p>普通页面</p>${'</div>' * 11000}';
    final checks = BookSiteChecks(
      repo,
      inspect: (_, _) async => inspectBookSiteHtml(source.endpoint, page),
    );
    final result = await checks.run([entry], CancellationToken());
    expect(result.failed, 1);
    expect((await repo.riskStore.get(source.id))!.adult, isTrue);
    final stored = BookSiteCheck.fromJson(
      await repo.store.read('books_site_check:${source.id}'),
      source,
    )!;
    expect(stored.inspection.textIncomplete, isTrue);
    expect(stored.needsRetry, isTrue);
    await fixture.services.settings.update({'filterAdult': true});
    expect(repo.sourceAllowed(source), isFalse);
  });

  test(
    'strong evidence is committed when homepage text coverage is incomplete',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final source = _source('partial risk', 'partial-risk.example');
      final entry = (await fixture.add([source])).single;
      final repo = fixture.services.books;
      final checks = BookSiteChecks(
        repo,
        inspect: (_, _) async => inspectBookSiteHtml(
          source.endpoint,
          '<p>在线赌场 立即下注</p>${'<br>' * 16500}<p>未覆盖</p>',
        ),
      );
      final summary = await checks.run([entry], CancellationToken());
      expect(summary.quarantined, 1);
      expect(summary.failed, 1);
      expect((await repo.riskStore.get(source.id))!.quarantinedHost, isTrue);
      expect(repo.sourceAllowed(source), isFalse);
      final saved = BookSiteCheck.fromJson(
        await repo.store.read('books_site_check:${source.id}'),
        source,
      )!;
      expect(saved.inspection.gamblingRisk, isTrue);
      expect(saved.inspection.textIncomplete, isTrue);
      expect(saved.needsRetry, isTrue);
      expect(
        saved.nextDue.difference(saved.checkedAt),
        const Duration(minutes: 30),
      );
    },
  );

  _riskWriteCancellationTests();
  _committedEvidenceTests();
  _supervisionChangeTests();
  _manualReviewRaceTests();
}

void _riskWriteCancellationTests() {
  for (final afterWrite in [false, true]) {
    test(
      'cancellation ${afterWrite ? 'after insert but before the final transaction check' : 'before the transaction'} rolls back the risk',
      () async {
        final fixture = await _Fixture.create();
        addTearDown(fixture.close);
        final source = _source('one', 'cancel-risk.example');
        final entry = (await fixture.add([source])).single;
        final repo = fixture.services.books;
        var policyNotifications = 0;
        void changed() => policyNotifications++;
        fixture.services.contentPolicy.addListener(changed);
        addTearDown(
          () => fixture.services.contentPolicy.removeListener(changed),
        );
        final entered = Completer<void>();
        final release = Completer<void>();
        Future<void> hold() async {
          if (!entered.isCompleted) entered.complete();
          await release.future;
        }

        if (afterWrite) {
          repo.afterSiteRiskWriteForTesting = hold;
        } else {
          repo.beforeEvidenceMutationForTesting = hold;
        }
        addTearDown(() {
          if (!release.isCompleted) release.complete();
          repo.beforeEvidenceMutationForTesting = null;
          repo.afterSiteRiskWriteForTesting = null;
        });
        final token = CancellationToken();
        final checks = BookSiteChecks(
          repo,
          inspect: (_, _) async => const BookSiteInspection(
            BookSiteFinding.gamblingClue,
            gamblingRisk: true,
          ),
        );
        final running = expectLater(
          checks.run([entry], token, enabledOnly: true),
          throwsA(isA<RequestCancelled>()),
        );
        await entered.future.timeout(const Duration(seconds: 5));
        token.cancel();
        release.complete();
        await running.timeout(const Duration(seconds: 5));
        expect(await repo.riskStore.get(source.id), isNull);
        expect(await repo.store.read('books_site_check:${source.id}'), isNull);
        expect(policyNotifications, 0);
        expect(
          (await repo.sourceEntry(BookKind.text, source.id))!.enabled,
          isTrue,
        );
      },
    );
  }
}

void _committedEvidenceTests() {
  test(
    'cancellation after commit still publishes the committed restriction',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final source = _source('one', 'committed-risk.example');
      final entry = (await fixture.add([source])).single;
      final repo = fixture.services.books;
      final entered = Completer<void>();
      final release = Completer<void>();
      repo.afterSiteRiskCommitForTesting = () async {
        entered.complete();
        await release.future;
      };
      addTearDown(() {
        if (!release.isCompleted) release.complete();
        repo.afterSiteRiskCommitForTesting = null;
      });
      var notifications = 0;
      void changed() => notifications++;
      fixture.services.contentPolicy.addListener(changed);
      addTearDown(() => fixture.services.contentPolicy.removeListener(changed));
      final token = CancellationToken();
      final checks = BookSiteChecks(
        repo,
        inspect: (_, _) async => const BookSiteInspection(
          BookSiteFinding.gamblingClue,
          gamblingRisk: true,
        ),
      );
      final running = expectLater(
        checks.run([entry], token, enabledOnly: true),
        throwsA(isA<RequestCancelled>()),
      );
      await entered.future.timeout(const Duration(seconds: 5));
      token.cancel();
      release.complete();
      await running.timeout(const Duration(seconds: 5));
      expect((await repo.riskStore.get(source.id))!.quarantined, isTrue);
      expect(repo.sourceAllowed(source), isFalse);
      expect(notifications, greaterThan(0));
      expect(await repo.store.read('books_site_check:${source.id}'), isNull);
    },
  );

  test(
    'filter change before commit discards the old homepage result',
    () async {
      final fixture = await _Fixture.create(adultVerified: true);
      addTearDown(fixture.close);
      await fixture.services.settings.update({'filterAdult': false});
      final source = _source('one', 'filter-commit.example');
      final entry = (await fixture.add([source])).single;
      final repo = fixture.services.books;
      final entered = Completer<void>();
      final release = Completer<void>();
      repo.beforeEvidenceMutationForTesting = () async {
        entered.complete();
        await release.future;
      };
      addTearDown(() {
        if (!release.isCompleted) release.complete();
        repo.beforeEvidenceMutationForTesting = null;
      });
      final checks = BookSiteChecks(
        repo,
        inspect: (_, _) async => const BookSiteInspection(
          BookSiteFinding.gamblingClue,
          gamblingRisk: true,
        ),
      );
      final running = expectLater(
        checks.run([entry], CancellationToken(), enabledOnly: true),
        throwsA(isA<RequestCancelled>()),
      );
      await entered.future.timeout(const Duration(seconds: 5));
      await fixture.services.settings.update({'filterAdult': true});
      release.complete();
      await running.timeout(const Duration(seconds: 5));
      expect(await repo.riskStore.get(source.id), isNull);
      expect(await repo.store.read('books_site_check:${source.id}'), isNull);
    },
  );
}

void _supervisionChangeTests() {
  test(
    'supervision enabled before commit cannot accept a supplied finding',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final source = _source('one', 'supervision-commit.example');
      final entry = (await fixture.add([source])).single;
      final repo = fixture.services.books;
      final draft = await fixture.services.supervision.prepareCredentials(
        'test-password-123',
      );
      final entered = Completer<void>();
      final release = Completer<void>();
      repo.beforeEvidenceMutationForTesting = () async {
        entered.complete();
        await release.future;
      };
      addTearDown(() {
        if (!release.isCompleted) release.complete();
        repo.beforeEvidenceMutationForTesting = null;
      });
      final checks = BookSiteChecks(
        repo,
        inspect: (_, _) async => const BookSiteInspection(
          BookSiteFinding.gamblingClue,
          gamblingRisk: true,
        ),
      );
      final running = expectLater(
        checks.run([entry], CancellationToken(), enabledOnly: true),
        throwsA(isA<RequestCancelled>()),
      );
      await entered.future.timeout(const Duration(seconds: 5));
      await fixture.services.supervision.saveCredentials(draft);
      release.complete();
      await running.timeout(const Duration(seconds: 5));
      expect(await repo.riskStore.get(source.id), isNull);
      expect(await repo.store.read('books_site_check:${source.id}'), isNull);
    },
  );
}

void _manualReviewRaceTests() {
  test(
    'manual check can still mark an otherwise allowed disabled source',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final source = _source('one', 'manual-disabled.example');
      await fixture.add([source]);
      final repo = fixture.services.books;
      await repo.saveSource(source, {'enabled': false});
      final entry = (await repo.sourceEntry(BookKind.text, source.id))!;
      final checks = BookSiteChecks(
        repo,
        inspect: (_, _) async => const BookSiteInspection(
          BookSiteFinding.gamblingClue,
          gamblingRisk: true,
        ),
      );
      final result = await checks.run([entry], CancellationToken());
      expect(result.quarantined, 1);
      expect((await repo.riskStore.get(source.id))!.quarantined, isTrue);
    },
  );

  test(
    'disabling an enabled-only source before commit skips its old result',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final source = _source('one', 'disabled-commit.example');
      final entry = (await fixture.add([source])).single;
      final repo = fixture.services.books;
      final entered = Completer<void>();
      final release = Completer<void>();
      repo.beforeEvidenceMutationForTesting = () async {
        entered.complete();
        await release.future;
      };
      addTearDown(() {
        if (!release.isCompleted) release.complete();
        repo.beforeEvidenceMutationForTesting = null;
      });
      final checks = BookSiteChecks(
        repo,
        inspect: (_, _) async => const BookSiteInspection(
          BookSiteFinding.gamblingClue,
          gamblingRisk: true,
        ),
      );
      final running = checks.run(
        [entry],
        CancellationToken(),
        enabledOnly: true,
      );
      await entered.future.timeout(const Duration(seconds: 5));
      repo.beforeEvidenceMutationForTesting = null;
      await repo.saveSource(source, {'enabled': false});
      release.complete();
      final result = await running.timeout(const Duration(seconds: 5));
      expect(result.checked, 0);
      expect(await repo.riskStore.get(source.id), isNull);
      expect(await repo.store.read('books_site_check:${source.id}'), isNull);
      expect(
        (await repo.sourceEntry(BookKind.text, source.id))!.enabled,
        isFalse,
      );
    },
  );

  _sameHostRetryTests();
  _reviewInvalidationTests();
  _reviewFailureTests();
}

void _sameHostRetryTests() {
  test(
    'same host retries a stale mark with the other eligible source',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final one = _source('one', 'shared-stale.example');
      final two = _source('two', 'shared-stale.example');
      final entries = await fixture.add([one, two]);
      final repo = fixture.services.books;
      final entered = Completer<void>();
      final release = Completer<void>();
      final sampleStarted = Completer<void>();
      final sample = Completer<BookSiteInspection>();
      BookSource? sampled;
      var held = false;
      repo.beforeEvidenceMutationForTesting = () async {
        if (held) return;
        held = true;
        entered.complete();
        await release.future;
      };
      addTearDown(() {
        if (!release.isCompleted) release.complete();
        if (!sample.isCompleted) {
          sample.complete(const BookSiteInspection(BookSiteFinding.sampled));
        }
        repo.beforeEvidenceMutationForTesting = null;
      });
      final checks = BookSiteChecks(
        repo,
        inspect: (source, _) {
          sampled = source;
          sampleStarted.complete();
          return sample.future;
        },
      );
      final running = checks.run(
        entries,
        CancellationToken(),
        enabledOnly: true,
      );
      await sampleStarted.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
      sample.complete(
        const BookSiteInspection(
          BookSiteFinding.gamblingClue,
          gamblingRisk: true,
        ),
      );
      await entered.future.timeout(const Duration(seconds: 5));
      final stale = sampled!;
      final eligible = stale.id == one.id ? two : one;
      final changed = BookSource.fromJson({...stale.toJson(), 'name': '更新的来源'});
      // Bypass the repository on purpose to simulate a restored DB snapshot with
      // no in-memory revision notification while the first marker waits.
      await repo.store.saveSource(stale, {'source': changed.toJson()});
      release.complete();
      await running.timeout(const Duration(seconds: 5));
      expect(await repo.riskStore.get(stale.id), isNull);
      expect((await repo.riskStore.get(eligible.id))!.quarantined, isTrue);
    },
  );
}

void _reviewInvalidationTests() {
  test(
    'manual review invalidates both pending checks for the same host',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final one = _source('one', 'reviewed-shared.example');
      final two = _source('two', 'reviewed-shared.example');
      final entries = await fixture.add([one, two]);
      final repo = fixture.services.books;
      final committed = Completer<void>();
      final publish = Completer<void>();
      final sampleStarted = Completer<void>();
      final sample = Completer<BookSiteInspection>();
      BookSource? sampled;
      repo.afterSiteRiskCommitForTesting = () async {
        committed.complete();
        await publish.future;
      };
      addTearDown(() {
        if (!publish.isCompleted) publish.complete();
        if (!sample.isCompleted) {
          sample.complete(const BookSiteInspection(BookSiteFinding.sampled));
        }
        repo.afterSiteRiskCommitForTesting = null;
      });
      final checks = BookSiteChecks(
        repo,
        inspect: (source, _) {
          sampled = source;
          sampleStarted.complete();
          return sample.future;
        },
      );
      final running = checks.run(
        entries,
        CancellationToken(),
        enabledOnly: true,
      );
      await sampleStarted.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
      sample.complete(
        const BookSiteInspection(
          BookSiteFinding.gamblingClue,
          gamblingRisk: true,
        ),
      );
      await committed.future.timeout(const Duration(seconds: 5));
      final assessment = (await repo.riskStore.get(sampled!.id))!;
      final review = BookSourceRiskEntry(
        sourceId: assessment.sourceId,
        name: assessment.name,
        host: assessment.host,
        adult: assessment.adult,
        quarantined: assessment.quarantined,
        fixedQuarantine: false,
        version: assessment.version,
        recordKey: assessment.key,
      );
      final reviewStarted = Completer<void>();
      late Future<void> reviewFuture;
      void reviewAfterPublication() {
        if (reviewStarted.isCompleted) return;
        reviewFuture = repo.clearSourceRisk(review);
        reviewStarted.complete();
      }

      // Begin review exactly when the committed risk is published, before the
      // other worker can reuse the shared host mark or persist its check.
      fixture.services.contentPolicy.addListener(reviewAfterPublication);
      addTearDown(
        () => fixture.services.contentPolicy.removeListener(
          reviewAfterPublication,
        ),
      );
      publish.complete();
      await reviewStarted.future.timeout(const Duration(seconds: 5));
      await reviewFuture.timeout(const Duration(seconds: 5));
      final result = await running.timeout(const Duration(seconds: 5));
      expect(result.checked, 0);
      expect(result.skipped, 2);
      expect((await repo.riskStore.get(sampled!.id))!.quarantined, isFalse);
      expect(await repo.store.read('books_site_check:${one.id}'), isNull);
      expect(await repo.store.read('books_site_check:${two.id}'), isNull);
      expect(await repo.sourceEntry(BookKind.text, one.id), isNotNull);
      expect(await repo.sourceEntry(BookKind.text, two.id), isNotNull);
    },
  );
}

void _reviewFailureTests() {
  test(
    'a failed review preserves evidence and invalidates an older sample',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final assessed = _source('assessed', 'prior-review.example');
      final pending = _source('pending', 'pending-review.example');
      final entries = await fixture.add([assessed, pending]);
      final repo = fixture.services.books;
      await repo.markSourceRisk(assessed, quarantine: true);
      final review = (await repo.sourceRiskEntries()).firstWhere(
        (entry) => entry.sourceId == assessed.id && entry.version > 0,
      );
      final stale = BookSourceRiskEntry(
        sourceId: review.sourceId,
        name: review.name,
        host: review.host,
        adult: review.adult,
        quarantined: review.quarantined,
        fixedQuarantine: review.fixedQuarantine,
        version: review.version + 1,
        recordKey: review.recordKey,
      );
      final started = Completer<void>();
      final response = Completer<BookSiteInspection>();
      addTearDown(() {
        if (!response.isCompleted) {
          response.complete(const BookSiteInspection(BookSiteFinding.sampled));
        }
      });
      final checks = BookSiteChecks(
        repo,
        inspect: (_, _) {
          started.complete();
          return response.future;
        },
      );
      final running = checks.run([
        entries.singleWhere((entry) => entry.source.id == pending.id),
      ], CancellationToken());
      await started.future.timeout(const Duration(seconds: 5));
      await expectLater(
        repo.clearSourceRisk(stale),
        throwsA(isA<FormatException>()),
      );
      response.complete(
        const BookSiteInspection(
          BookSiteFinding.gamblingClue,
          gamblingRisk: true,
        ),
      );
      final result = await running.timeout(const Duration(seconds: 5));
      expect(result.checked, 0);
      expect((await repo.riskStore.get(assessed.id))!.quarantined, isTrue);
      expect(await repo.riskStore.get(pending.id), isNull);
      expect(await repo.store.read('books_site_check:${pending.id}'), isNull);
    },
  );

  test('repository close waits for an already-started review', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final source = _source('closing', 'closing-review.example');
    await fixture.add([source]);
    final repo = fixture.services.books;
    await repo.markSourceRisk(source, quarantine: true);
    final review = (await repo.sourceRiskEntries()).firstWhere(
      (entry) => entry.sourceId == source.id && entry.version > 0,
    );
    final entered = Completer<void>();
    final release = Completer<void>();
    repo.beforeEvidenceMutationForTesting = () async {
      entered.complete();
      await release.future;
    };
    addTearDown(() {
      if (!release.isCompleted) release.complete();
      repo.beforeEvidenceMutationForTesting = null;
    });
    final operation = repo.clearSourceRisk(review);
    await entered.future.timeout(const Duration(seconds: 5));
    var closed = false;
    final closing = repo.close().then((_) => closed = true);
    await Future<void>.delayed(Duration.zero);
    expect(closed, isFalse);
    release.complete();
    await operation.timeout(const Duration(seconds: 5));
    await closing.timeout(const Duration(seconds: 5));
    expect(closed, isTrue);
    expect((await repo.riskStore.get(source.id))!.quarantined, isFalse);
  });
}

void _storedCheckTests() {
  test('stored results expire and are discarded when source rules change', () {
    final source = _source('one', 'one.example');
    expect(bookSiteInspectionTarget(source).toString(), 'https://one.example/');
    final now = DateTime.now();
    final check = BookSiteCheck(
      const BookSiteInspection(BookSiteFinding.sampled),
      now,
      bookSourceCheckFingerprint(source),
    );
    expect(BookSiteCheck.fromJson(check.toJson(), source), isNotNull);
    expect(check.isDue(now.add(const Duration(days: 6))), isFalse);
    expect(check.isDue(now.add(const Duration(days: 7))), isTrue);
    final updated = BookSource.fromJson({...source.toJson(), 'name': '更新后'});
    expect(updated.id, source.id);
    expect(BookSiteCheck.fromJson(check.toJson(), updated), isNull);
  });

  test('unconfirmed results back off and legacy records retry promptly', () {
    final source = _source('one', 'retry.example');
    final now = DateTime.utc(2026, 11, 16);
    const failures = [
      BookSiteFinding.sameSiteRedirect,
      BookSiteFinding.externalRedirect,
      BookSiteFinding.httpError,
      BookSiteFinding.timeout,
      BookSiteFinding.networkError,
      BookSiteFinding.unsupported,
    ];
    for (final finding in failures) {
      final old = BookSiteCheck(
        BookSiteInspection(finding),
        now,
        bookSourceCheckFingerprint(source),
      ).toJson()..remove('consecutiveFailures');
      final legacy = BookSiteCheck.fromJson(old, source)!;
      expect(legacy.needsRetry, isTrue, reason: finding.name);
      expect(legacy.isDue(now.add(const Duration(minutes: 29))), isFalse);
      expect(legacy.isDue(now.add(const Duration(minutes: 30))), isTrue);
      expect(legacy.isDue(now.subtract(const Duration(minutes: 6))), isTrue);
      final next = BookSiteCheck.after(legacy.inspection, now, source, legacy);
      expect(next.consecutiveFailures, 2);
      expect(next.nextDue, now.add(const Duration(hours: 1)));
    }

    var check = BookSiteCheck.after(
      const BookSiteInspection(BookSiteFinding.timeout),
      now,
      source,
      null,
    );
    for (var i = 0; i < 20; i++) {
      check = BookSiteCheck.after(check.inspection, now, source, check);
    }
    expect(check.consecutiveFailures, 7);
    expect(check.nextDue, now.add(const Duration(hours: 24)));
    final saved = check.toJson();
    for (final count in [999999999, -1, 'invalid']) {
      final restored = BookSiteCheck.fromJson({
        ...saved,
        'consecutiveFailures': count,
      }, source)!;
      expect(
        restored.nextDue.difference(now),
        lessThanOrEqualTo(bookSiteMaxRetryInterval),
      );
      expect(restored.isDue(now.add(const Duration(hours: 24))), isTrue);
    }
    final recovered = BookSiteCheck.after(
      const BookSiteInspection(BookSiteFinding.sampled),
      now,
      source,
      check,
    );
    expect(recovered.consecutiveFailures, 0);
    expect(recovered.nextDue, now.add(const Duration(days: 7)));
    final changed = BookSource.fromJson({...source.toJson(), 'name': '新版来源'});
    final newVersion = BookSiteCheck.after(
      check.inspection,
      now,
      changed,
      check,
    );
    expect(newVersion.consecutiveFailures, 1);
  });
}

void _batchRiskTests() {
  test(
    'a partial strong-risk result retains earlier advisory script evidence',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final source = _source('history-risk', 'history-risk.example');
      final entry = (await fixture.add([source])).single;
      final repo = fixture.services.books;
      var strong = false;
      final checks = BookSiteChecks(
        repo,
        inspect: (source, _) async => inspectBookSiteHtml(
          source.endpoint,
          strong
              ? '<p>在线赌场 立即下注</p><script src="/external.js"></script>'
              : "<script>location.href='https://other.example/';</script>",
        ),
      );
      await checks.run([entry], CancellationToken());
      final before = BookSiteCheck.fromJson(
        await repo.store.read('books_site_check:${source.id}'),
        source,
      )!;
      expect(before.pendingScriptClues, hasLength(1));
      strong = true;
      final summary = await checks.run([entry], CancellationToken());
      expect(summary.quarantined, 1);
      expect((await repo.riskStore.get(source.id))!.quarantinedHost, isTrue);
      final after = BookSiteCheck.fromJson(
        await repo.store.read('books_site_check:${source.id}'),
        source,
      )!;
      expect(after.inspection.gamblingRisk, isTrue);
      expect(after.inspection.scriptReview.hasClues, isFalse);
      expect(after.historicalScriptClues, before.pendingScriptClues);
    },
  );

  test(
    'script clues are persisted without quarantining or changing choices',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final source = _source('script', 'script-review.example');
      final entry = (await fixture.add([source])).single;
      final repo = fixture.services.books;
      final checks = BookSiteChecks(
        repo,
        inspect: (source, _) async => inspectBookSiteHtml(
          source.endpoint,
          "<script>location.href='https://private.example/?secret=token';</script>",
        ),
      );
      final result = await checks.run([entry], CancellationToken());
      expect(result.checked, 1);
      expect(result.quarantined, 0);
      expect(await repo.riskStore.get(source.id), isNull);
      final raw = await repo.store.read('books_site_check:${source.id}');
      expect(raw.toString(), isNot(contains('private.example')));
      expect(raw.toString(), isNot(contains('secret=token')));
      final saved = BookSiteCheck.fromJson(raw, source)!;
      expect(saved.inspection.scriptReview.hasClues, isTrue);
      final after = (await repo.sourceEntry(BookKind.text, source.id))!;
      expect(after.enabled, isTrue);
      expect(after.favorite, isTrue);
    },
  );

  _batchNotificationTests();
}

void _batchNotificationTests() {
  test(
    'same host is fetched once and strong evidence covers both sources',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final one = _source('one', 'shared.example');
      final two = _source('two', 'shared.example');
      final entries = await fixture.add([one, two]);
      var calls = 0;
      final checks = BookSiteChecks(
        fixture.services.books,
        inspect: (source, token) async {
          calls++;
          return const BookSiteInspection(
            BookSiteFinding.gamblingClue,
            gamblingRisk: true,
          );
        },
      );
      await checks.run(entries, CancellationToken());
      expect(calls, 1);
      expect(
        await fixture.services.books.sourceEntry(BookKind.text, one.id),
        isNull,
      );
      expect(
        await fixture.services.books.sourceEntry(BookKind.text, two.id),
        isNull,
      );
      final risks = await fixture.services.books.sourceRiskEntries();
      expect(
        risks.any((risk) => risk.host == 'shared.example' && risk.quarantined),
        isTrue,
      );
    },
  );

  test('a risk notification does not cancel checking another host', () async {
    final fixture = await _Fixture.create(adultVerified: true);
    addTearDown(fixture.close);
    final one = _source('one', 'first-risk.example');
    final two = _source('two', 'second-risk.example');
    final entries = await fixture.add([one, two]);
    final token = CancellationToken();
    final policy = fixture.services.contentPolicy;
    var notifications = 0;
    void onPolicyChange() => notifications++;

    policy.addListener(onPolicyChange);
    addTearDown(() => policy.removeListener(onPolicyChange));
    final checks = BookSiteChecks(
      fixture.services.books,
      inspect: (source, token) async => const BookSiteInspection(
        BookSiteFinding.gamblingClue,
        gamblingRisk: true,
      ),
    );
    final result = await checks.run(entries, token);
    expect(result.quarantined, 2);
    expect(notifications, greaterThanOrEqualTo(2));
    expect(token.isCancelled, isFalse);
    expect(
      await fixture.services.books.sourceEntry(BookKind.text, one.id),
      isNull,
    );
    expect(
      await fixture.services.books.sourceEntry(BookKind.text, two.id),
      isNull,
    );
    // The run must remove its listener rather than cancel a completed token.
    await fixture.services.settings.update({'filterAdult': false});
    expect(token.isCancelled, isFalse);
  });
}

void _batchFailureTests() {
  test(
    'damaged source revision is unconfirmed and rebuilt without losing bound clues',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final source = _source('damage', 'revision-damage.example');
      final entry = (await fixture.add([source])).single;
      final repo = fixture.services.books;
      var fail = false;
      final checks = BookSiteChecks(
        repo,
        inspect: (source, _) async => fail
            ? const BookSiteInspection(BookSiteFinding.timeout)
            : inspectBookSiteHtml(
                source.endpoint,
                "<script>location.href='https://other.example/';</script>",
              ),
      );
      await checks.run([entry], CancellationToken());
      final first = (await checks.load([entry]))[source.id]!;
      final oldRevision = first.siteRevision;
      expect(first.pendingScriptClues, hasLength(1));
      await repo.store.db.write(BookSiteRevisions.upsertSql, [
        BookSiteRevisions.key(source.id),
        '{bad',
      ]);
      final damaged = (await checks.load([entry]))[source.id]!;
      expect(damaged.inspection.finding, BookSiteFinding.sourceChanged);
      expect(damaged.isDue(DateTime.now()), isTrue);
      expect(damaged.historicalScriptClues, first.pendingScriptClues);
      fail = true;
      await checks.run([entry], CancellationToken());
      final after = (await checks.load([entry]))[source.id]!;
      expect(after.siteRevision, isNot(oldRevision));
      expect(after.inspection.finding, BookSiteFinding.timeout);
      expect(after.consecutiveFailures, 1);
      expect(after.historicalScriptClues, first.pendingScriptClues);
    },
  );

  test(
    'one failed site does not stop unrelated checks or change user choices',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final one = _source('one', 'failure.example');
      final two = _source('two', 'working.example');
      final entries = await fixture.add([one, two]);
      final checks = BookSiteChecks(
        fixture.services.books,
        inspect: (source, token) async {
          if (source.id == one.id) throw const FormatException('fixture error');
          return const BookSiteInspection(BookSiteFinding.sampled);
        },
      );
      final result = await checks.run(entries, CancellationToken());
      expect(result.failed, 1);
      expect(result.checked, 1);
      final failed = BookSiteCheck.fromJson(
        await fixture.services.books.store.read('books_site_check:${one.id}'),
        one,
      );
      expect(failed!.inspection.finding, BookSiteFinding.unsupported);
      expect(failed.needsRetry, isTrue);
      expect(failed.consecutiveFailures, 1);
      expect(
        await fixture.services.books.store.read('books_site_check:${two.id}'),
        isNotNull,
      );
      final after = await fixture.services.books.sourceEntry(
        BookKind.text,
        two.id,
      );
      expect(after!.enabled, isTrue);
      expect(after.favorite, isTrue);
    },
  );
}

void _inFlightInvalidationTests() {
  for (final strong in [false, true]) {
    test(
      'in-flight source ABA rejects ${strong ? 'strong risk and' : ''} the old result',
      () async {
        final fixture = await _Fixture.create();
        addTearDown(fixture.close);
        final source = _source('aba-flight', 'aba-flight.example');
        final entry = (await fixture.add([source])).single;
        final started = Completer<void>();
        final response = Completer<BookSiteInspection>();
        final checks = BookSiteChecks(
          fixture.services.books,
          inspect: (_, _) {
            started.complete();
            return response.future;
          },
        );
        final run = checks.run([entry], CancellationToken());
        await started.future.timeout(const Duration(seconds: 5));
        final revised = BookSource.fromJson({
          ...source.toJson(),
          'name': '临时版本',
        });
        // Exercise the durable generation independently of repository listeners.
        await fixture.services.books.store.saveSource(source, {
          'source': revised.toJson(),
        });
        await fixture.services.books.store.saveSource(revised, {
          'source': source.toJson(),
        });
        response.complete(
          strong
              ? const BookSiteInspection(
                  BookSiteFinding.gamblingClue,
                  gamblingRisk: true,
                )
              : const BookSiteInspection(BookSiteFinding.sampled),
        );
        final result = await run.timeout(const Duration(seconds: 5));
        expect(result.skipped, 1);
        expect(await fixture.services.books.riskStore.get(source.id), isNull);
        expect(
          await fixture.services.books.store.read(
            'books_site_check:${source.id}',
          ),
          isNull,
        );
      },
    );
  }

  _sharedHostTests();
  _inFlightRevocationTests();
}

void _sharedHostTests() {
  test(
    'shared host response does not publish for an ABA-changed source',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final first = _source('host-first', 'same-host-aba.example');
      final second = _source('host-second', 'same-host-aba.example');
      final entries = await fixture.add([first, second]);
      final started = Completer<void>();
      final response = Completer<BookSiteInspection>();
      var calls = 0;
      final checks = BookSiteChecks(
        fixture.services.books,
        inspect: (_, _) {
          calls++;
          if (!started.isCompleted) started.complete();
          return response.future;
        },
      );
      final run = checks.run(entries, CancellationToken());
      await started.future.timeout(const Duration(seconds: 5));
      final revised = BookSource.fromJson({...second.toJson(), 'name': '暂存版本'});
      await fixture.services.books.store.saveSource(second, {
        'source': revised.toJson(),
      });
      await fixture.services.books.store.saveSource(revised, {
        'source': second.toJson(),
      });
      response.complete(
        inspectBookSiteHtml(
          first.endpoint,
          "<script>location.href='https://other.example/';</script>",
        ),
      );
      final result = await run.timeout(const Duration(seconds: 5));
      expect(calls, 1);
      expect(result.checked, 1);
      expect(result.skipped, 1);
      expect(
        await fixture.services.books.store.read('books_site_check:${first.id}'),
        isNotNull,
      );
      expect(
        await fixture.services.books.store.read(
          'books_site_check:${second.id}',
        ),
        isNull,
      );
    },
  );

  test('an adult-filter round trip still cancels a direct check', () async {
    final fixture = await _Fixture.create(adultVerified: true);
    addTearDown(fixture.close);
    await _expectPolicyRoundTripCancels(
      fixture,
      () => fixture.services.settings.update({'filterAdult': false}),
      () => fixture.services.settings.update({'filterAdult': true}),
    );
  });

  test('a disabled supervision rule round trip still cancels', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final supervision = fixture.services.supervision;
    final credentials = await supervision.prepareCredentials(
      'test-password-123',
    );
    await supervision.saveCredentials(credentials);
    Future<void> authorize(Future<void> Function() action) =>
        supervision.execute(
          SensitiveOperation.supervision,
          action,
          password: 'test-password-123',
        );
    await authorize(() => supervision.setEnabled(false));
    expect(supervision.enabled, isFalse);
    await _expectPolicyRoundTripCancels(
      fixture,
      () => authorize(
        () => supervision.updateRules(SupervisionRules(keywords: ['屏蔽词'])),
      ),
      () => authorize(() => supervision.updateRules(SupervisionRules())),
    );
  });
}

void _inFlightRevocationTests() {
  for (final remove in [false, true]) {
    test(
      'stale result is discarded if a source is ${remove ? 'deleted' : 'updated'}',
      () async {
        final fixture = await _Fixture.create();
        addTearDown(fixture.close);
        final source = _source('one', 'change.example');
        final entry = (await fixture.add([source])).single;
        final started = Completer<void>();
        final response = Completer<BookSiteInspection>();
        final checks = BookSiteChecks(
          fixture.services.books,
          inspect: (source, token) {
            started.complete();
            return response.future;
          },
        );
        final run = checks.run([entry], CancellationToken());
        await started.future;
        if (remove) {
          await fixture.services.books.removeSource(source);
        } else {
          final changed = BookSource.fromJson({
            ...source.toJson(),
            'name': '更新的来源',
          });
          await fixture.services.books.store.saveSource(source, {
            'source': changed.toJson(),
          });
        }
        response.complete(
          const BookSiteInspection(
            BookSiteFinding.gamblingClue,
            gamblingRisk: true,
          ),
        );
        expect((await run).checked, 0);
        expect(
          await fixture.services.books.store.read(
            'books_site_check:${source.id}',
          ),
          isNull,
        );
        expect(
          (await fixture.services.books.sourceRiskEntries()).where(
            (risk) => risk.host == 'change.example',
          ),
          isEmpty,
        );
      },
    );
  }

  test(
    'supervision changing in flight prevents a result or risk write',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      final source = _source('one', 'supervision.example');
      final entry = (await fixture.add([source])).single;
      final draft = await fixture.services.supervision.prepareCredentials(
        'test-password-123',
      );
      final started = Completer<void>();
      final response = Completer<BookSiteInspection>();
      final checks = BookSiteChecks(
        fixture.services.books,
        inspect: (source, token) {
          started.complete();
          return response.future;
        },
      );
      final run = checks.run([entry], CancellationToken());
      await started.future;
      await fixture.services.supervision.saveCredentials(draft);
      response.complete(
        const BookSiteInspection(
          BookSiteFinding.gamblingClue,
          gamblingRisk: true,
        ),
      );
      await expectLater(run, throwsA(isA<RequestCancelled>()));
      expect(
        await fixture.services.books.store.read(
          'books_site_check:${source.id}',
        ),
        isNull,
      );
      expect(await fixture.services.books.riskStore.get(source.id), isNull);
    },
  );
}

Future<void> _expectPolicyRoundTripCancels(
  _Fixture fixture,
  Future<void> Function() change,
  Future<void> Function() restore,
) async {
  final source = _source('round-trip', 'policy-round-trip.example');
  final entry = (await fixture.add([source])).single;
  final started = Completer<void>();
  final response = Completer<BookSiteInspection>();
  addTearDown(() {
    if (!response.isCompleted) {
      response.complete(const BookSiteInspection(BookSiteFinding.sampled));
    }
  });
  final token = CancellationToken();
  final checks = BookSiteChecks(
    fixture.services.books,
    inspect: (_, _) {
      started.complete();
      return response.future;
    },
  );
  final originalPolicy = bookSitePolicySnapshot(fixture.services.contentPolicy);
  final running = expectLater(
    checks.run([entry], token, enabledOnly: true),
    throwsA(isA<RequestCancelled>()),
  );
  await started.future.timeout(const Duration(seconds: 5));
  await change().timeout(const Duration(seconds: 15));
  expect(token.isCancelled, isTrue);
  await restore().timeout(const Duration(seconds: 15));
  expect(
    bookSitePolicySnapshot(fixture.services.contentPolicy),
    originalPolicy,
  );
  expect(token.isCancelled, isTrue);
  response.complete(
    const BookSiteInspection(BookSiteFinding.gamblingClue, gamblingRisk: true),
  );
  await running.timeout(const Duration(seconds: 5));
  expect(await fixture.services.books.riskStore.get(source.id), isNull);
  expect(
    await fixture.services.books.store.read('books_site_check:${source.id}'),
    isNull,
  );
}

void _riskRetentionTests() {
  test('an ordinary later check never clears existing risk evidence', () async {
    final fixture = await _Fixture.create();
    addTearDown(fixture.close);
    final source = _source('one', 'old-risk.example');
    final entry = (await fixture.add([source])).single;
    await fixture.services.books.markSourceRisk(source, quarantine: true);
    final checks = BookSiteChecks(
      fixture.services.books,
      inspect: (source, token) async =>
          const BookSiteInspection(BookSiteFinding.sampled),
    );
    expect((await checks.run([entry], CancellationToken())).checked, 0);
    final risks = await fixture.services.books.sourceRiskEntries();
    expect(
      risks.any((risk) => risk.host == 'old-risk.example' && risk.quarantined),
      isTrue,
    );
  });
}

BookSource _source(String key, String host, {BookKind kind = BookKind.text}) =>
    BookSource.fromJson({
      'name': '示例 $key',
      'kind': kind.name,
      'format': 'feed',
      'url': 'https://$host/feed?token=private',
      'sourceKey': 'fixture:$key',
    });

final class _Fixture {
  _Fixture(this.temp, this.services);
  final VerifiedTempDirectory temp;
  final AppServices services;

  static Future<_Fixture> create({bool adultVerified = false}) async {
    final temp = await VerifiedTempDirectory.create('book-site-check-');
    final services = AppServices.scoped(temp.directory, AppDatabase.memory());
    if (adultVerified) {
      await services.db.write(
        'INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)',
        [installationAccessKey, upgradedInstallationAccess],
      );
    }
    await services.supervision.load();
    await services.settings.load();
    return _Fixture(temp, services);
  }

  Future<List<BookSourceEntry>> add(List<BookSource> sources) async {
    final changes = await services.books.importSources(sources);
    expect(changes.added, sources.length);
    for (final source in sources) {
      await services.books.saveSource(source, {
        'enabled': true,
        'favorite': true,
      });
    }
    final entries = await services.books.sources(BookKind.text);
    return entries
        .where((entry) => sources.any((s) => s.id == entry.source.id))
        .toList();
  }

  Future<void> primeSiteChecks(List<BookSource> sources) async {
    final ids = sources.map((source) => source.id).toSet();
    final entries = (await services.books.sources(
      BookKind.text,
    )).where((entry) => ids.contains(entry.source.id)).toList();
    expect(entries.length, sources.length);
    final checks = BookSiteChecks(
      services.books,
      inspect: (_, _) async =>
          const BookSiteInspection(BookSiteFinding.sampled),
    );
    final result = await checks.run(entries, CancellationToken());
    expect(result.checked, sources.length);
  }

  Future<void> close() async {
    await services.close();
    await temp.delete();
  }
}

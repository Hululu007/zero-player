import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/persistence/installation_metadata.dart';
import 'package:zero_player/features/books/application/book_site_checks.dart';
import 'package:zero_player/features/books/data/aoaostar_book_catalog.dart';
import 'package:zero_player/features/books/data/book_site_inspection.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_sources_page.dart';

import '../../test_support/verified_temp_directory.dart';

void main() {
  _maintenanceTests();
  _siteRecordStatusTests();
  _quarantineReviewPageTests();
  _sourceListPolicyRaceTests();
  _ruleCluePageTests();
  _pageScriptClueTests();
  _domainSaleCluePageTests();
}

void _maintenanceTests() {
  test(
    'management reuses unchanged rows only, never a removed or replaced source',
    () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final store = BookStore(db);
      final cache = BookSourceRowCache();
      final source = _source('原始渠道', 'row-cache.example');
      final key = 'books_source:${source.id}';
      Future<List<BookSourceEntry>> read() =>
          store.sources(const [], rowCache: cache);
      await store.write(key, {'source': source.toJson(), 'enabled': true});
      final first = (await read()).single;
      expect((await read()).single, same(first));
      await store.write(key, {
        'source': {...source.toJson(), 'name': '更新后的渠道'},
        'group': '本机标签',
        'enabled': false,
      });
      final replaced = (await read()).single;
      expect(replaced.source.name, '更新后的渠道');
      expect(replaced.group, '本机标签');
      expect(replaced.enabled, isFalse);
      expect(
        await store.sources(const [], enabledOnly: true, rowCache: cache),
        isEmpty,
      );
      final builtin = BookSource.fromJson(source.toJson(), builtin: true);
      expect(
        (await store.sources([builtin], rowCache: cache)).single.source,
        same(builtin),
      );
      expect((await read()).single.source.name, '更新后的渠道');
      await store.write(key, {'source': source.toJson(), 'removed': true});
      expect(await read(), isEmpty);
    },
  );

  testWidgets(
    'rapid maintenance toggles keep a single refresh and selection follows the category',
    (tester) async {
      late VerifiedTempDirectory temp;
      late AppServices services;
      final sources = [
        for (var i = 0; i < 120; i++)
          _source('维护样本$i', 'maintenance-$i.example'),
      ];
      final assessed = _source('现场标记样本', 'assessed-source.example');
      await tester.runAsync(() async {
        temp = await VerifiedTempDirectory.create('book-maintenance-ui-');
        services = AppServices.scoped(temp.directory, AppDatabase.memory());
        await services.db.write(
          'INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)',
          [installationAccessKey, upgradedInstallationAccess],
        );
        await services.supervision.load();
        await services.settings.load();
        await services.settings.update({'filterAdult': false});
        await _skipCatalogSeed(services);
        await services.books.importSources([...sources, assessed]);
        await services.books.markSourceRisk(assessed, adult: true);
      });
      final release = Completer<void>();
      var hold = false;
      var active = 0;
      var reads = 0;
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await _close(tester, services, temp);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: BookSourcesPage(
            services: services,
            kind: BookKind.text,
            afterSourceReadForTesting: () async {
              reads++;
              if (!hold) return;
              active++;
              await release.future;
              active--;
            },
          ),
        ),
      );
      await _openSourceSearch(tester);
      await tester.enterText(find.byType(TextField).first, '维护样本');
      await _waitFor(tester, () => find.text('维护样本0').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(find.byTooltip('来源操作').evaluate().length, lessThan(20));
      final initial = reads;
      for (var i = 0; i < 20; i++) {
        await tester.tap(find.text('渠道维护'));
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.text('网页抽查'), i.isEven ? findsOneWidget : findsNothing);
      }
      expect(reads, initial);
      hold = true;
      await tester.runAsync(
        () => services.books.store.write('books_refresh_test', 1),
      );
      await _waitFor(tester, () => active == 1);
      for (var i = 2; i < 5; i++) {
        await tester.runAsync(
          () => services.books.store.write('books_refresh_test', i),
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        expect(active, 1);
      }
      hold = false;
      release.complete();
      await _waitFor(tester, () => reads >= initial + 2);
      await tester.tap(find.text('批量选择'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全选筛选结果'));
      await tester.pumpAndSettle();
      expect(find.text('清空 120 项'), findsOneWidget);
      await tester.tap(find.text('来源分类'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('普通'));
      await tester.pumpAndSettle();
      expect(find.text('没有符合条件的来源'), findsOneWidget);
      expect(find.text('清空 0 项'), findsOneWidget);
      await tester.tap(find.widgetWithText(ActionChip, '普通'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('待核实'));
      await tester.pumpAndSettle();
      expect(find.text('维护样本0'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, assessed.name);
      await tester.pumpAndSettle();
      expect(find.text('没有符合条件的来源'), findsOneWidget);
      await tester.tap(find.text('待核实'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('可能含成人内容'));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(CheckboxListTile, assessed.name),
        findsOneWidget,
      );
      await tester.runAsync(
        () => services.settings.update({'filterAdult': true}),
      );
      await tester.pump();
      expect(
        find.widgetWithText(CheckboxListTile, assessed.name),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );
}

void _siteRecordStatusTests() {
  testWidgets(
    'source page distinguishes unavailable records from read failures',
    (tester) async {
      tester.view.physicalSize = const Size(600, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      late VerifiedTempDirectory temp;
      late AppServices services;
      final absent = _source('状态测试无记录', 'status-absent.example');
      final damaged = _source('状态测试坏记录', 'status-damaged.example');
      final failed = _source('状态测试连接失败', 'status-timeout.example');
      await tester.runAsync(() async {
        temp = await VerifiedTempDirectory.create('book-site-status-ui-');
        services = AppServices.scoped(temp.directory, AppDatabase.memory());
        await services.supervision.load();
        await services.settings.load();
        await _skipCatalogSeed(services);
        await services.books.importSources([absent, damaged, failed]);
        await _primeCurrentSample(services, failed);
        final revision = await services.books.store.siteRevisions.get(
          failed.id,
        );
        final timeout = BookSiteCheck.after(
          const BookSiteInspection(BookSiteFinding.timeout),
          DateTime.now(),
          failed,
          null,
          siteRevision: revision,
        );
        await services.books.store.write(
          'books_site_check:${failed.id}',
          timeout.toJson(),
        );
        await services.books.store.write('books_site_check:${damaged.id}', {
          'bad': true,
        });
      });
      addTearDown(() => _close(tester, services, temp));
      var failSiteRead = false;
      await tester.pumpWidget(
        MaterialApp(
          home: BookSourcesPage(
            services: services,
            kind: BookKind.text,
            beforeSiteReadForTesting: () => failSiteRead
                ? Future.error(StateError('controlled local read failure'))
                : Future.value(),
          ),
        ),
      );
      await _openSourceSearch(tester);
      await tester.enterText(find.byType(TextField).first, '状态测试');
      final absentTile = find.widgetWithText(ListTile, absent.name);
      final damagedTile = find.widgetWithText(ListTile, damaged.name);
      final failedTile = find.widgetWithText(ListTile, failed.name);
      Finder status(Finder tile, String text) =>
          find.descendant(of: tile, matching: find.textContaining(text));
      await _waitFor(
        tester,
        () =>
            status(absentTile, '无可用抽查记录').evaluate().isNotEmpty &&
            status(damagedTile, '无可用抽查记录').evaluate().isNotEmpty &&
            status(failedTile, '连接超时，未确认').evaluate().isNotEmpty,
      );
      failSiteRead = true;
      await tester.runAsync(
        () => services.books.store.write('site-ui-refresh', true),
      );
      await _waitFor(
        tester,
        () =>
            status(absentTile, '抽查记录读取失败，请重试').evaluate().isNotEmpty &&
            status(failedTile, '抽查记录读取失败，请重试').evaluate().isNotEmpty,
      );
      expect(status(absentTile, '无可用抽查记录'), findsNothing);
      await tester.tap(find.text('疑似网页脚本'));
      await tester.pump();
      expect(find.text('网页抽查记录读取失败，无法筛选，请重试'), findsOneWidget);
      expect(find.text('没有符合条件的来源'), findsNothing);
      await tester.tap(find.text('疑似网页脚本'));
      await tester.pump();
      failSiteRead = false;
      await tester.runAsync(
        () => services.books.store.write('site-ui-refresh', false),
      );
      await _waitFor(
        tester,
        () =>
            status(absentTile, '无可用抽查记录').evaluate().isNotEmpty &&
            status(failedTile, '连接超时，未确认').evaluate().isNotEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );
}

void _domainSaleCluePageTests() {
  testWidgets(
    'source page omits sale labels and descriptions without changing sources',
    (tester) async {
      tester.view.physicalSize = const Size(480, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      late VerifiedTempDirectory temp;
      late AppServices services;
      final current = _source('出售测试当前', 'sale-current.example');
      final historical = _source('出售测试历史', 'sale-history.example');
      final normal = _source('出售测试普通', 'sale-normal.example');
      const saleHtml =
          '<html><body><h1>This domain is for sale</h1>'
          '<h3>Contact the owner</h3><form></form></body></html>';
      await tester.runAsync(() async {
        temp = await VerifiedTempDirectory.create('book-page-sale-ui-');
        services = AppServices.scoped(temp.directory, AppDatabase.memory());
        await services.supervision.load();
        await services.settings.load();
        await _skipCatalogSeed(services);
        await services.books.importSources([current, historical, normal]);
        await services.books.saveSource(historical, {'enabled': false});
        for (final source in [current, historical]) {
          await _primeCurrentSample(services, source);
          final revision = (await services.books.store.siteRevisions.get(
            source.id,
          ))!;
          final root = Uri(
            scheme: 'https',
            host: source.endpoint.host,
            path: '/',
          );
          final first = BookSiteCheck.after(
            inspectBookSiteHtml(root, saleHtml),
            DateTime(2026, 11, 15, 8, 30),
            source,
            null,
            siteRevision: revision,
          );
          final observed = source == historical
              ? BookSiteCheck.after(
                  const BookSiteInspection(BookSiteFinding.timeout),
                  DateTime(2026, 11, 15, 9, 30),
                  source,
                  first,
                  siteRevision: revision,
                )
              : first;
          await services.books.store.write(
            'books_site_check:${source.id}',
            observed.toJson(),
          );
        }
      });
      addTearDown(() => _close(tester, services, temp));
      await tester.pumpWidget(
        MaterialApp(
          home: BookSourcesPage(services: services, kind: BookKind.text),
        ),
      );
      await _openSourceSearch(tester);
      await tester.enterText(find.byType(TextField).first, '出售测试');
      final currentTile = find.widgetWithText(ListTile, current.name);
      final historicalTile = find.widgetWithText(ListTile, historical.name);
      final ordinaryTile = find.widgetWithText(ListTile, normal.name);
      await _waitFor(
        tester,
        () =>
            currentTile.evaluate().isNotEmpty &&
            historicalTile.evaluate().isNotEmpty &&
            ordinaryTile.evaluate().isNotEmpty,
      );
      expect(find.text('域名出售线索'), findsNothing);
      expect(find.textContaining('疑似域名出售静态结构'), findsNothing);
      expect(find.textContaining('历史域名出售线索'), findsNothing);
      expect(find.text('疑似网页脚本'), findsOneWidget);
      expect(currentTile, findsOneWidget);
      expect(historicalTile, findsOneWidget);
      expect(ordinaryTile, findsOneWidget);
      await tester.runAsync(() async {
        expect(
          (await services.books.sourceEntry(
            BookKind.text,
            historical.id,
          ))!.enabled,
          isFalse,
        );
        expect(await services.books.riskStore.get(current.id), isNull);
      });
      expect(tester.takeException(), isNull);
    },
  );
}

void _pageScriptClueTests() {
  testWidgets('unchanged revisions do not repeatedly reload the source page', (
    tester,
  ) async {
    late Directory root;
    late VerifiedTempDirectory temp;
    late AppServices services;
    final source = _source('稳定刷新源', 'stable-refresh.example');
    await tester.runAsync(() async {
      temp = await VerifiedTempDirectory.create('book-page-stable-ui-');
      root = temp.directory;
      services = AppServices.scoped(root, AppDatabase.memory());
      await services.supervision.load();
      await services.settings.load();
      await _skipCatalogSeed(services);
      await services.books.importSources([source]);
      await services.books.store.siteRevisions.ensure({source.id});
    });
    addTearDown(() => _close(tester, services, temp));
    var reads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: BookSourcesPage(
          services: services,
          kind: BookKind.text,
          afterSourceReadForTesting: () async {
            reads++;
          },
        ),
      ),
    );
    await _openSourceSearch(tester);
    await tester.enterText(find.byType(TextField).first, '稳定刷新源');
    await _waitFor(
      tester,
      () => find.widgetWithText(ListTile, '稳定刷新源').evaluate().isNotEmpty,
    );
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    final before = reads;
    await tester.runAsync(() async {
      await services.books.store.siteRevisions.ensure({source.id});
      await services.books.store.siteRevisions.ensure({source.id});
    });
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    expect(reads, before);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'script filter keeps historical clues until a complete sample clears them',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      late Directory root;
      late VerifiedTempDirectory temp;
      late AppServices services;
      final source = _source('历史网页线索', 'history.example');
      late BookSiteCheck partial;
      await tester.runAsync(() async {
        temp = await VerifiedTempDirectory.create('book-page-history-ui-');
        root = temp.directory;
        services = AppServices.scoped(root, AppDatabase.memory());
        await services.supervision.load();
        await services.settings.load();
        await _skipCatalogSeed(services);
        await services.books.importSources([source]);
        await _primeCurrentSample(services, source);
        final revision = (await services.books.store.siteRevisions.get(
          source.id,
        ))!;
        final first = BookSiteCheck.after(
          inspectBookSiteHtml(
            source.endpoint,
            "<script>location.href='https://other.example/';</script>",
          ),
          DateTime(2026, 11, 15, 8, 30),
          source,
          null,
          siteRevision: revision,
        );
        partial = BookSiteCheck.after(
          inspectBookSiteHtml(
            source.endpoint,
            "<script src='/external.js'></script><script>eval(atob('YWxlcnQoMSk='));</script>",
          ),
          DateTime(2026, 11, 15, 9, 30),
          source,
          first,
          siteRevision: revision,
        );
        await services.books.store.write(
          'books_site_check:${source.id}',
          partial.toJson(),
        );
        final entries = await services.books.sources(BookKind.text);
        final stored = (await services.bookSiteChecks.load(
          entries,
        ))[source.id]!;
        expect(stored.siteRevision, revision);
        expect(stored.fingerprint, bookSourceCheckFingerprint(source));
        expect(
          stored.inspection.scriptReview.clues,
          partial.inspection.scriptReview.clues,
        );
        expect(
          stored.historicalScriptClues.keys,
          partial.historicalScriptClues.keys,
        );
      });
      addTearDown(() => _close(tester, services, temp));
      await tester.pumpWidget(
        MaterialApp(
          home: BookSourcesPage(services: services, kind: BookKind.text),
        ),
      );
      await _openSourceSearch(tester);
      await tester.enterText(find.byType(TextField).first, '历史网页线索');
      final tile = find.widgetWithText(ListTile, '历史网页线索');
      final currentClue = find.descendant(
        of: tile,
        matching: find.textContaining('本次内联脚本含解码后动态求值写法'),
      );
      final historicalClue = find.descendant(
        of: tile,
        matching: find.textContaining('历史网页脚本待复核：跨源跳转写法'),
      );
      await _waitFor(
        tester,
        () =>
            tile.evaluate().isNotEmpty &&
            currentClue.evaluate().isNotEmpty &&
            historicalClue.evaluate().isNotEmpty,
      );
      expect(currentClue, findsOneWidget);
      expect(historicalClue, findsOneWidget);
      await tester.tap(find.text('疑似网页脚本'));
      await tester.pump();
      expect(tile, findsOneWidget);
      await tester.runAsync(() async {
        final completed = BookSiteCheck.after(
          inspectBookSiteHtml(source.endpoint, '<p>普通页面</p>'),
          DateTime(2026, 11, 15, 10, 30),
          source,
          partial,
          siteRevision: partial.siteRevision,
        );
        await services.books.store.write(
          'books_site_check:${source.id}',
          completed.toJson(),
        );
      });
      await _waitFor(
        tester,
        () =>
            tile.evaluate().isEmpty &&
            find.text('没有符合条件的来源').evaluate().isNotEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('small source page filters homepage script clues', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    late Directory root;
    late VerifiedTempDirectory temp;
    late AppServices services;
    final warning = _source('网页测试线索', 'warning.example');
    final ordinary = _source('网页测试普通', 'ordinary.example');
    await tester.runAsync(() async {
      temp = await VerifiedTempDirectory.create('book-page-script-ui-');
      root = temp.directory;
      services = AppServices.scoped(root, AppDatabase.memory());
      await services.supervision.load();
      await services.settings.load();
      await _skipCatalogSeed(services);
      await services.books.importSources([warning, ordinary]);
      await _primeCurrentSample(services, warning);
      final revision = (await services.books.store.siteRevisions.get(
        warning.id,
      ))!;
      final inspection = inspectBookSiteHtml(
        warning.endpoint,
        "<script>location.href='https://other.example/';</script>",
      );
      await services.books.store.write(
        'books_site_check:${warning.id}',
        BookSiteCheck.after(
          inspection,
          DateTime.now(),
          warning,
          null,
          siteRevision: revision,
        ).toJson(),
      );
    });
    addTearDown(() => _close(tester, services, temp));
    await tester.pumpWidget(
      MaterialApp(
        home: BookSourcesPage(services: services, kind: BookKind.text),
      ),
    );
    await _openSourceSearch(tester);
    await tester.enterText(find.byType(TextField).first, '网页测试');
    await _waitFor(tester, () => find.text('网页测试普通').evaluate().isNotEmpty);
    expect(find.text('网页测试普通'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('网页测试线索'),
      80,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('跨源跳转写法，待复核'), findsOneWidget);
    await tester.ensureVisible(find.text('疑似网页脚本'));
    await tester.tap(find.text('疑似网页脚本'));
    await tester.pump();
    expect(find.text('网页测试线索'), findsOneWidget);
    expect(find.text('网页测试普通'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

void _ruleCluePageTests() {
  testWidgets(
    'dynamic rule clues can be filtered without hiding other sources',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      late Directory root;
      late VerifiedTempDirectory temp;
      late AppServices services;
      final ordinary = _source('普通规则源', 'ordinary.example');
      final historical = _source('历史规则源', 'm.nshkedu.com');
      final dynamicSource = BookSource.fromJson({
        ..._source('动态规则源', 'dynamic.example').toJson(),
        'legado': {
          'rules': {'content': '@js: eval(result)'},
        },
      });
      await tester.runAsync(() async {
        temp = await VerifiedTempDirectory.create('book-rule-clue-ui-');
        root = temp.directory;
        services = AppServices.scoped(root, AppDatabase.memory());
        await services.supervision.load();
        await services.settings.load();
        await _skipCatalogSeed(services);
        await services.books.importSources([
          ordinary,
          dynamicSource,
          historical,
        ]);
      });
      addTearDown(() => _close(tester, services, temp));
      await tester.pumpWidget(
        MaterialApp(
          home: BookSourcesPage(services: services, kind: BookKind.text),
        ),
      );
      await _openSourceSearch(tester);
      await tester.enterText(find.byType(TextField).first, '规则源');
      await _waitFor(tester, () => find.text('动态规则源').evaluate().isNotEmpty);
      expect(find.textContaining('规则含动态求值，待复核'), findsOneWidget);
      expect(find.text('普通规则源'), findsOneWidget);
      await tester.tap(find.text('动态求值'));
      await tester.pump();
      expect(find.text('动态规则源'), findsOneWidget);
      expect(find.text('普通规则源'), findsNothing);
      await tester.tap(find.text('动态求值'));
      await tester.pump();
      expect(find.text('普通规则源'), findsOneWidget);
      expect(find.textContaining('2026-11-15 首页防护检出，待复核'), findsOneWidget);
      await tester.tap(find.text('历史检出'));
      await tester.pump();
      expect(find.text('历史规则源'), findsOneWidget);
      expect(find.text('普通规则源'), findsNothing);
      await tester.tap(find.text('历史检出'));
      await tester.pump();
      expect(find.text('普通规则源'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

void _quarantineReviewPageTests() {
  testWidgets(
    'small source page presents samples and allows reviewing quarantine',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      late Directory root;
      late VerifiedTempDirectory temp;
      late AppServices services;
      final shown = _source('样本抽查', 'shown.example');
      final risk = _source('待复核源', 'risk.example');
      await tester.runAsync(() async {
        temp = await VerifiedTempDirectory.create('book-site-ui-');
        root = temp.directory;
        services = AppServices.scoped(root, AppDatabase.memory());
        await services.supervision.load();
        await services.settings.load();
        await _skipCatalogSeed(services);
        await services.books.importSources([shown, risk]);
        await services.books.saveSource(shown, {'enabled': true});
        await services.books.markSourceRisk(risk, quarantine: true);
        await _primeCurrentSample(services, shown);
        final check = BookSiteCheck.after(
          const BookSiteInspection(BookSiteFinding.gamblingClue),
          DateTime(2026, 11, 15, 8, 30),
          shown,
          null,
          siteRevision: await services.books.store.siteRevisions.get(shown.id),
        );
        await services.books.store.write(
          'books_site_check:${shown.id}',
          check.toJson(),
        );
        await services.books.sources(BookKind.text);
      });
      addTearDown(() => _close(tester, services, temp));
      await tester.pumpWidget(
        MaterialApp(
          home: BookSourcesPage(services: services, kind: BookKind.text),
        ),
      );
      await _openSourceSearch(tester);
      await tester.enterText(find.byType(TextField).first, '样本抽查');
      await _waitFor(
        tester,
        () => find.textContaining('网页：疑似博彩文字线索').evaluate().isNotEmpty,
      );
      await tester.tap(find.widgetWithText(FilterChip, '批量选择'));
      await tester.pumpAndSettle();
      expect(find.byType(CheckboxListTile), findsOneWidget);
      expect(find.text('一键停用'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilterChip, '退出批量选择'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('渠道维护'));
      await tester.pumpAndSettle();
      expect(find.text('网页抽查'), findsOneWidget);
      expect(find.text('风险记录'), findsOneWidget);
      expect(find.textContaining('不执行网页脚本'), findsNothing);
      await tester.tap(find.text('自动检测说明'));
      await tester.pumpAndSettle();
      expect(find.textContaining('不执行网页脚本'), findsOneWidget);
      expect(find.textContaining('定期抽查已启用书源的首页'), findsOneWidget);
      expect(find.textContaining('每 30 分钟'), findsNothing);
      await tester.ensureVisible(find.text('自动检测说明'));
      await tester.tap(find.text('自动检测说明'));
      await tester.pumpAndSettle();
      expect(find.textContaining('网页：疑似博彩文字线索'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('风险记录'));
      await _waitFor(tester, () => find.text('待复核源').evaluate().isNotEmpty);
      expect(find.text('待复核源'), findsOneWidget);
      expect(find.text('人工复核'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('人工复核'));
      await _waitFor(tester, () => find.text('确认解除').evaluate().isNotEmpty);
      expect(find.text('确认解除'), findsOneWidget);
      await tester.tap(find.text('确认解除'));
      await _waitFor(
        tester,
        () => find.textContaining('已解除该条风险记录').evaluate().isNotEmpty,
      );
      await _waitFor(
        tester,
        () => find.byType(LinearProgressIndicator).evaluate().isEmpty,
      );
      await _openSourceSearch(tester);
      await tester.enterText(find.byType(TextField).first, '待复核源');
      await _waitFor(
        tester,
        () => find.widgetWithText(ListTile, '待复核源').evaluate().isNotEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );
}

void _sourceListPolicyRaceTests() {
  for (final changePolicy in [true, false]) {
    testWidgets(
      'source list rechecks ${changePolicy ? 'adult filtering' : 'the group'} between reads',
      (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        late Directory root;
        late VerifiedTempDirectory temp;
        late AppServices services;
        final source = _source('受控分组样本', 'control.example');
        await tester.runAsync(() async {
          temp = await VerifiedTempDirectory.create('book-source-policy-ui-');
          root = temp.directory;
          services = AppServices.scoped(root, AppDatabase.memory());
          await services.db.write(
            'INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)',
            [installationAccessKey, upgradedInstallationAccess],
          );
          await services.supervision.load();
          await services.settings.load();
          if (changePolicy) {
            await services.settings.update({'filterAdult': false});
          }
          await _skipCatalogSeed(services);
          await services.books.importSources([source]);
          if (changePolicy) {
            await services.books.saveSource(source, {'group': '肉文'});
          }
        });
        final readStarted = Completer<void>();
        final resume = Completer<void>();
        var held = false;
        addTearDown(() async {
          if (!resume.isCompleted) resume.complete();
          await _close(tester, services, temp);
        });
        await tester.pumpWidget(
          MaterialApp(
            home: BookSourcesPage(
              services: services,
              kind: BookKind.text,
              afterSourceReadForTesting: () async {
                if (held) return;
                held = true;
                readStarted.complete();
                await resume.future;
              },
            ),
          ),
        );
        await _openSourceSearch(tester);
        await tester.enterText(find.byType(TextField).first, '受控分组样本');
        await _waitFor(tester, () => readStarted.isCompleted);
        await tester.runAsync(() async {
          if (changePolicy) {
            await services.settings.update({'filterAdult': true});
          } else {
            await services.books.saveSource(source, {'group': '肉文'});
          }
        });
        resume.complete();
        for (var i = 0; i < 400; i++) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          expect(find.widgetWithText(ListTile, '受控分组样本'), findsNothing);
          if (find.byType(LinearProgressIndicator).evaluate().isEmpty) break;
        }
        expect(find.byType(LinearProgressIndicator), findsNothing);
        expect(find.text('没有符合条件的来源'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

Future<void> _skipCatalogSeed(AppServices services) async {
  final revision = (await AoaoStarBookCatalog.load()).revision;
  final filter = services.contentPolicy.filterAdult ? 'filtered' : 'all';
  await services.books.store.write(
    'books_catalog_revision',
    '$revision:adult-$filter:2',
  );
}

Future<void> _primeCurrentSample(
  AppServices services,
  BookSource source,
) async {
  final entry = (await services.books.sources(
    source.kind,
  )).singleWhere((entry) => entry.source.id == source.id);
  final checks = BookSiteChecks(
    services.books,
    inspect: (_, _) async => const BookSiteInspection(BookSiteFinding.sampled),
  );
  final result = await checks.run([entry], CancellationToken());
  expect(result.checked, 1);
}

Future<void> _waitFor(WidgetTester tester, bool Function() complete) async {
  for (var i = 0; i < 400 && !complete(); i++) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  expect(complete(), isTrue, reason: '页面应在完成本地异步操作后更新');
}

Future<void> _close(
  WidgetTester tester,
  AppServices services,
  VerifiedTempDirectory temp,
) async {
  await tester.pumpWidget(const SizedBox.shrink());
  var closed = false;
  Object? failure;
  final closing = services.close().then(
    (_) => closed = true,
    onError: (Object error) {
      failure = error;
      closed = true;
      return true;
    },
  );
  for (var i = 0; i < 400 && !closed; i++) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
  }
  expect(closed, isTrue, reason: '应用资源应完成关闭');
  await closing;
  if (failure != null) throw failure!;
  await tester.runAsync(temp.delete);
}

BookSource _source(String name, String host) => BookSource.fromJson({
  'name': name,
  'kind': 'text',
  'format': 'feed',
  'url': 'https://$host/feed',
});

Future<void> _openSourceSearch(WidgetTester tester) async {
  final button = find.byTooltip('搜索渠道');
  if (button.evaluate().isEmpty) return;
  await tester.tap(button);
  await tester.pump();
}

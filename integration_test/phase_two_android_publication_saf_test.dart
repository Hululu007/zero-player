import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/app/product_app.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/epub_source.dart';
import 'package:zero_player/features/books/data/rich_book.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/rich_work_history.dart';
import 'package:zero_player/features/books/presentation/epub_html_viewport.dart';
import 'package:zero_player/features/books/presentation/rich_reader_page.dart';
import 'package:zero_player/features/publications/application/publication_library.dart';
import 'package:zero_player/features/publications/domain/publication.dart';
import 'package:zero_player/features/publications/domain/publication_library.dart';
import 'package:zero_player/features/publications/presentation/publications_page.dart';

import '../test_support/local_book_fixtures.dart';

part 'phase_two_android_publication_saf_fixtures.dart';
part 'phase_two_android_published_epub_route.dart';
part 'phase_two_android_published_pdf_route.dart';

const _branch = '档案校订';
const _fact = '校订本与底本使用同一份馆藏目录。';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const publishedPdfDigest = String.fromEnvironment(
    'PHASE_TWO_PUBLISHED_PDF_SHA256',
  );
  if (Platform.isAndroid && publishedPdfDigest.isNotEmpty) {
    testWidgets(
      'DocumentsUI restores a published PDF work exported from Windows',
      (tester) => _restorePublishedPdf(tester, publishedPdfDigest),
      timeout: const Timeout(Duration(minutes: 6)),
    );
    return;
  }
  const publishedDigest = String.fromEnvironment(
    'PHASE_TWO_PUBLISHED_EPUB_SHA256',
  );
  if (Platform.isAndroid && publishedDigest.isNotEmpty) {
    testWidgets(
      'DocumentsUI restores a published EPUB work exported from Windows',
      (tester) => _restorePublishedEpub(tester, publishedDigest),
      timeout: const Timeout(Duration(minutes: 6)),
    );
    return;
  }
  const run = bool.fromEnvironment('ZERO_PLAYER_ANDROID_PUBLICATION_SAF_TEST');
  registerAndroidPublicationSafTests(run: run);
}

void registerAndroidPublicationSafTests({required bool run}) {
  for (final sample in _samples()) {
    testWidgets(
      'DocumentsUI restores the ${sample.formatLabel} original, revision and work history offline',
      (tester) => _exerciseNativeLibrary(tester, sample),
      skip: !Platform.isAndroid || !run,
      timeout: const Timeout(Duration(minutes: 8)),
    );
  }
}

Future<void> _exerciseNativeLibrary(
  WidgetTester tester,
  _SafSample sample,
) async {
  final cache = await getTemporaryDirectory();
  final files = await Directory(p.join(cache.path, 'zp-saf-fixtures')).create();
  await _stageFixture(tester, sample, files);
  final source = _SafLibrary(await AppServices.create());
  _SafLibrary? restored;
  final previousCounters = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  try {
    await source.openShelf(tester);
    final initialRequests = _networkRequests();
    expect(await source.holdings(), isEmpty);
    final holding = await _importOriginal(tester, sample, files, source);
    final history = await _seedHistory(source, holding, sample);
    await _writeFiles(tester, source, sample, files);
    final independent = await _reopenExport(tester, source, sample);
    expect(_networkRequests(), initialRequests);
    await source.detach(tester, files, '${sample.id}-source');
    expect(await source.file(holding).exists(), isFalse);
    expect(await source.file(independent).exists(), isFalse);
    _action(sample, 'disconnect');
    await _awaitAck(tester, files, sample, 'disconnect');

    restored = _SafLibrary(await AppServices.create());
    await restored.openShelf(tester);
    final restoreRequests = _networkRequests();
    expect(await restored.holdings(), isEmpty);
    final restoredHolding = await _restorePackage(tester, sample, restored);
    await _verifyRestoredHistory(
      tester,
      sample,
      restored,
      restoredHolding,
      history,
    );
    expect(_networkRequests(), restoreRequests);
    expect(tester.takeException(), isNull);
    _result(sample, {
      'originalSha256': sample.originalDigest,
      'editionSha256': independent.digest,
      'format': holding.format.name,
      'zipMember': sample.memberPath,
      'revisions': history.revisions.length,
      'factLocked': true,
      'networkRequests': 0,
    });
    await restored.detach(tester, files, '${sample.id}-restored');
  } finally {
    PerformanceCounters.enabled = previousCounters;
    await tester.pumpWidget(const SizedBox.shrink());
    await restored?.close();
    await source.close();
  }
}

int _networkRequests() =>
    PerformanceCounters.snapshot()['network.started'] ?? 0;

Future<PublicationHolding> _importOriginal(
  WidgetTester tester,
  _SafSample sample,
  Directory files,
  _SafLibrary source,
) async {
  if (sample.id == 'epub') {
    await _openPicker(tester, sample, 'cancel-open');
    await _awaitAck(tester, files, sample, 'cancel-open');
    expect(await source.holdings(), isEmpty);
  }
  await _openPicker(tester, sample, 'open-source');
  if (sample.memberPath case final path?) {
    await _tap(tester, find.widgetWithText(CheckboxListTile, '保留 ZIP 原包'));
    await _tap(tester, find.textContaining(path));
  }
  await _notice(tester, '图书已入库');
  var holding = (await source.holdings()).single;
  await _checkOriginal(source, holding, sample);
  if (sample.id == 'epub') {
    await _openPicker(tester, sample, 'open-duplicate');
    await _notice(tester, '图书已入库');
    holding = (await source.holdings()).single;
    await _checkOriginal(source, holding, sample);
  }
  return holding;
}

Future<void> _writeFiles(
  WidgetTester tester,
  _SafLibrary source,
  _SafSample sample,
  Directory files,
) async {
  await _bookAction(tester, sample, '导出图书文件', 'save-original');
  await _awaitAck(tester, files, sample, 'save-original');
  if (sample.memberPath != null) {
    await _bookAction(tester, sample, '另存 ZIP 原包', 'save-zip');
    await _notice(tester, '已另存 ZIP 原包');
  }
  await _openBranch(tester, sample);
  _action(sample, 'save-edition');
  await _tap(
    tester,
    find.widgetWithText(FilledButton, '另存 ${sample.formatLabel}'),
  );
  await _notice(tester, '已另存 ${sample.formatLabel}');
  await _tap(tester, find.text('关闭'));
  await _bookAction(tester, sample, '备份作品包', 'save-work');
  await _notice(tester, '已保存作品包');
  final original = (await source.holdings()).single;
  await _checkOriginal(source, original, sample);
}

Future<PublicationHolding> _reopenExport(
  WidgetTester tester,
  _SafLibrary source,
  _SafSample sample,
) async {
  await _openPicker(tester, sample, 'open-edition');
  await _notice(tester, '图书已入库');
  final holdings = await source.holdings();
  expect(holdings, hasLength(2));
  final independent = holdings.singleWhere(
    (item) => item.digest != sample.originalDigest,
  );
  expect(independent.format, sample.format);
  final text = await _chapterText(
    sample.format,
    await source.file(independent).readAsBytes(),
  );
  expect(text, contains(sample.replacement));
  expect(text, isNot(contains(sample.quote)));
  return independent;
}

Future<PublicationHolding> _restorePackage(
  WidgetTester tester,
  _SafSample sample,
  _SafLibrary restored,
) async {
  if (sample.id == 'epub') {
    await _openPicker(tester, sample, 'open-work-cancel');
    await _notice(tester, '1 条分支 · 4 个历史版本');
    await _tap(tester, find.text('取消'));
    expect(await restored.holdings(), isEmpty);
  }
  await _openPicker(tester, sample, 'open-work');
  await _notice(tester, '1 条分支 · 4 个历史版本');
  if (sample.memberPath case final path?) {
    expect(find.text('包内成员 $path'), findsOneWidget);
  }
  await _tap(tester, find.widgetWithText(FilledButton, '恢复作品'));
  await _notice(tester, '图书已入库');
  final item = (await restored.holdings()).single;
  await _checkOriginal(restored, item, sample);
  return item;
}

Future<void> _verifyRestoredHistory(
  WidgetTester tester,
  _SafSample sample,
  _SafLibrary restored,
  PublicationHolding item,
  RichWorkHistory original,
) async {
  final module = restored.services.publications;
  final opened = await module.library.open(item, CancellationToken());
  try {
    final session = module.library.editionsFor(opened);
    final recovered = await session.history();
    expect(recovered.toJson(), original.toJson());
    final branch = recovered.named(_branch);
    expect(
      recovered.view(branch.head).facts.values.single.entry.locked,
      isTrue,
    );
    final historical = recovered.lineage(branch.head).last;
    final version = await session.build(historical.id, session.check);
    expect(
      await _chapterText(sample.format, version.bytes),
      contains(sample.draft),
    );
  } finally {
    await module.space.unlease(opened.lease);
  }
  await _openBranch(tester, sample);
  await _tap(tester, find.text('设定与提纲'));
  await _notice(tester, _fact);
  expect(find.textContaining('已锁定'), findsOneWidget);
  await _tap(tester, find.text('关闭').hitTestable().last);
  await _tap(tester, find.widgetWithText(FilledButton, '阅读此版本'));
  final reader = find.byType(RichReaderPage).hitTestable();
  await _waitFor(
    tester,
    () => reader.evaluate().length == 1,
    'restored reader',
  );
  expect(tester.widget<RichReaderPage>(reader).editionLabel, '$_branch · 版本 4');
}

Future<void> _openBranch(WidgetTester tester, _SafSample sample) async {
  await _bookAction(tester, sample, '阅读分支');
  await _tap(tester, find.text(_branch));
  await _notice(tester, '原文选区');
}

Future<void> _bookAction(
  WidgetTester tester,
  _SafSample sample,
  String label, [
  String? activity,
]) async {
  _clearNotice(tester);
  await _tap(tester, find.byTooltip('图书操作'));
  if (activity != null) _action(sample, activity);
  await _tap(tester, find.text(label));
}

Future<void> _openPicker(
  WidgetTester tester,
  _SafSample sample,
  String activity,
) async {
  _clearNotice(tester);
  _action(sample, activity);
  await _tap(tester, find.text('本地导入'));
}

void _clearNotice(WidgetTester tester) {
  final page = find.byType(PublicationsPage);
  if (page.evaluate().isNotEmpty) {
    ScaffoldMessenger.maybeOf(
      tester.element(page.first),
    )?.removeCurrentSnackBar();
  }
}

Future<void> _notice(WidgetTester tester, String label) => _waitFor(
  tester,
  () => find.textContaining(label, findRichText: true).evaluate().isNotEmpty,
  label,
);

Future<void> _tap(WidgetTester tester, Finder button) async {
  final target = button.hitTestable();
  if (button.evaluate().length == 1 && target.evaluate().isEmpty) {
    await tester.ensureVisible(button);
  }
  await _waitFor(tester, () => target.evaluate().length == 1, 'tap $button');
  await tester.tap(target);
  await tester.pump(const Duration(milliseconds: 420));
}

Future<void> _waitFor(
  WidgetTester tester,
  bool Function() ready,
  String reason,
) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 70)) {
    await tester.pump(const Duration(milliseconds: 45));
    await Future<void>.delayed(const Duration(milliseconds: 45));
  }
  expect(ready(), isTrue, reason: reason);
}

Future<void> _awaitAck(
  WidgetTester tester,
  Directory files,
  _SafSample sample,
  String operation,
) async {
  final marker = File(p.join(files.path, '${sample.id}-$operation.ready'));
  await _waitFor(tester, marker.existsSync, 'Android $operation');
  await tester.pump(const Duration(milliseconds: 700));
}

void _action(_SafSample sample, String operation) =>
    debugPrintSynchronously('ZP_SAF_ACTION ${sample.id} $operation');

void _result(_SafSample sample, Map<String, Object?> data) =>
    debugPrintSynchronously(
      'ZP_SAF_RESULT ${jsonEncode({'sample': sample.id, ...data})}',
    );

final class _SafLibrary {
  _SafLibrary(this.services);
  final AppServices services;
  bool _closed = false;

  Future<List<PublicationHolding>> holdings() =>
      services.publications.library.holdings();

  File file(PublicationHolding item) =>
      services.publications.space.managedFile(item.digest, item.format);

  Future<void> openShelf(WidgetTester tester) async {
    await services.settings.update({
      'cinemaEnabled': false,
      'liveEnabled': false,
      'radioEnabled': false,
      'musicEnabled': false,
      'networkNovelsEnabled': false,
      'networkComicsEnabled': false,
      'networkAudiobooksEnabled': false,
      'cloudResourcesEnabled': false,
      'localVideoEnabled': false,
      'startFullscreen': false,
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [servicesProvider.overrideWithValue(services)],
        child: const ProductApp(),
      ),
    );
    await _tap(tester, find.widgetWithText(NavigationDestination, '阅读'));
    await _tap(
      tester,
      find.widgetWithText(ListTile, '出版图书').hitTestable().last,
    );
    await _tap(tester, find.widgetWithText(Tab, '书库'));
    await _waitFor(
      tester,
      () => find.text('本地导入').hitTestable().evaluate().length == 1,
      'publication shelf',
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await services.close();
  }

  Future<void> detach(
    WidgetTester tester,
    Directory cache,
    String label,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await close();
    final detached = await Directory(p.join(cache.path, label)).create();
    final publications = Directory(p.join(services.root.path, 'publications'));
    await publications.rename(p.join(detached.path, 'publications'));
    for (final name in [
      'zero-player.sqlite',
      'zero-player.sqlite-wal',
      'zero-player.sqlite-shm',
    ]) {
      final file = File(p.join(services.root.path, name));
      if (await file.exists()) await file.rename(p.join(detached.path, name));
    }
  }
}

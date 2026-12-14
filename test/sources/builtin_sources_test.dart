import 'package:zero_player/core/channel_profile.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/sources/application/builtin_sources.dart';
import 'package:zero_player/features/sources/data/source_repository.dart';
import 'package:zero_player/features/sources/data/source_diagnostics_store.dart';
import 'package:zero_player/features/sources/domain/source_diagnostics.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _requestedFavoritesTest();
  _kanjuDefaultTests();
  test('restore reuses an equivalent manual source identity', () async {
    final db = AppDatabase.memory();
    addTearDown(db.close);
    final repository = SourceRepository(db);
    final uri = Uri.parse('https://360zy.com/api.php/provide/vod/');
    final equivalent = uri.replace(
      queryParameters: {...uri.queryParameters, 'at': 'json'},
    );
    final id = await repository.saveManual('我的接口', equivalent);
    final builtins = BuiltinSources(repository);
    await builtins.initialize();
    await repository.batch([id], enabled: false, suppressed: true);
    await builtins.initialize(restore: true);
    expect((await repository.find(id))!.available, isTrue);
    expect((await repository.find(id))!.name, '我的接口');
  });
  test(
    'prechecked defaults apply once, preserve choices and restore explicitly',
    () async {
      final db = AppDatabase.memory();
      final repository = SourceRepository(db);
      try {
        final builtins = BuiltinSources(repository);
        await builtins.initialize();
        final all = await repository.all();
        expect(all, isNotEmpty);
        expect(
          all.where((s) => s.enabled).map((s) => s.name),
          unorderedEquals([
            '看剧AI',
            '555电影',
            '360资源站',
            '洛雪TV',
            '光速资源',
            '最大资源采集网',
          ]),
        );
        expect(all.any((s) => s.classification == 'adult'), isFalse);
        expect(all.length, fullChannels ? greaterThan(6) : equals(6));
        final selected = all.firstWhere((s) => s.enabled);
        await repository.batch([selected.id], enabled: false, suppressed: true);
        await builtins.initialize();
        expect((await repository.find(selected.id))!.suppressed, isTrue);
        await builtins.initialize(restore: true);
        expect((await repository.find(selected.id))!.available, isTrue);
      } finally {
        await db.close();
      }
    },
  );
}

void _requestedFavoritesTest() {
  test(
    'requested website favorites seed once and preserve user choices',
    () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final repository = SourceRepository(db);
      final builtins = BuiltinSources(repository);
      await builtins.initialize();
      for (final host in [
        'tv.lxyy.club',
        if (fullChannels) 'www.kankanya.me',
      ]) {
        final source = (await repository.all()).singleWhere(
          (s) => s.endpoint.host == host,
        );
        expect(source.enabled, host == 'tv.lxyy.club');
        expect(source.favorite, isTrue);
        expect(source.kind, host == 'tv.lxyy.club' ? 'webHome' : 'macCmsHtml');
        await repository.favorite(source.id, false);
        await repository.batch([source.id], enabled: false, suppressed: true);
      }
      await builtins.initialize();
      for (final source
          in (await repository.all(includeSuppressed: true)).where(
            (s) =>
                {'tv.lxyy.club', 'www.kankanya.me'}.contains(s.endpoint.host),
          )) {
        expect(source.favorite, isFalse);
        expect(source.enabled, isFalse);
        expect(source.suppressed, isTrue);
      }
    },
  );
}

void _kanjuDefaultTests() {
  test(
    'Kanju starts enabled, survives timeouts and respects explicit choices',
    () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final repository = SourceRepository(db);
      final builtins = BuiltinSources(repository);
      await builtins.initialize();
      final item = (await repository.all()).singleWhere(
        (s) => s.kind == 'kanju',
      );
      expect(item.name, '看剧AI');
      expect(item.available, isTrue);
      Future<void> observe(String state) => SourceDiagnosticsStore(db).save(
        item.id,
        SourceDiagnostics(state: state, checkedAt: DateTime.now()),
        applyPolicy: true,
      );
      await observe('inconclusive');
      expect((await repository.find(item.id))!.enabled, isTrue);
      expect(
        (await repository.find(item.id))!.diagnostics!.state,
        'inconclusive',
      );
      await repository.setEnabled(item.id, false);
      await observe('inconclusive');
      await builtins.initialize();
      expect((await repository.find(item.id))!.enabled, isFalse);
      await builtins.initialize(restore: true);
      expect((await repository.find(item.id))!.available, isTrue);
      await observe('missingDomain');
      expect((await repository.find(item.id))!.enabled, isFalse);
    },
  );
  test('Kanju defaults respect supervision', () async {
    final db = AppDatabase.memory();
    addTearDown(db.close);
    final repository = SourceRepository(db, canEnable: () => false);
    await BuiltinSources(repository).initialize();
    final item = (await repository.all()).singleWhere((s) => s.kind == 'kanju');
    expect(item.enabled, isFalse);
  });
}

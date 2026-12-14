import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/channel_profile.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/aoaostar_book_catalog.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/bundled_book_policy.dart';
import 'package:zero_player/features/live/data/live_repository.dart';
import 'package:zero_player/features/radio/data/radio_repository.dart';
import 'package:zero_player/features/radio/data/radio_subscription_file.dart';
import 'package:zero_player/features/sources/application/builtin_sources.dart';
import 'package:zero_player/features/sources/application/subscription_service.dart';
import 'package:zero_player/features/sources/data/source_repository.dart';
import 'package:zero_player/features/sources/domain/source_catalog.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  _packageTests();
  _readingTests();
  _videoTests();
  _broadcastTests();
}

void _packageTests() {
  test(
    'selected package excludes the raw, audited and private libraries',
    () async {
      final assets = (await AssetManifest.loadFromAssetBundle(
        rootBundle,
      )).listAssets();
      for (final path in assets) {
        expect(
          path.startsWith('resources/') ||
              path.contains('/legado/') ||
              path.endsWith('/R18.json') ||
              path.contains('source_candidates') ||
              path.contains('source_audit') ||
              path.contains('tvbox_candidates') ||
              (!fullChannels && path.startsWith('assets/channels/full.')),
          isFalse,
          reason: path,
        );
      }
      final catalog = await AoaoStarBookCatalog.load();
      final packed = (await catalog.read()).sources;
      expect(packed.every(distributableBookSource), isTrue);
      expect(packed.any((s) => s.kind == BookKind.text), fullChannels);
      expect(packed.where((s) => s.kind == BookKind.audio), isNotEmpty);
      for (final pack in catalog.packs) {
        expect(
          (await catalog.read(
            packId: pack.id,
          )).sources.every(distributableBookSource),
          isTrue,
        );
      }
    },
  );
}

void _readingTests() {
  test(
    'fresh installation, repeat seeding, restore and optional reading imports',
    () async {
      final temp = await Directory.systemTemp.createTemp('channel-profile-');
      final services = AppServices.scoped(temp, AppDatabase.memory());
      addTearDown(() async {
        await services.close();
        await temp.delete(recursive: true);
      });
      await services.settings.load();
      await services.supervision.load();
      final books = services.books;
      await books.ensureCatalog();
      await books.ensureCatalog();
      const novels = {'影书网', '精华书阁', '得奇小说网', '笔趣阁', '速读谷', '古龙全集', 'UU看书'};
      for (final kind in BookKind.values) {
        final expected = switch (kind) {
          BookKind.text => novels,
          BookKind.comic => {'新人漫画'},
          BookKind.audio => {
            'Project Gutenberg 公版有声书',
            '书音FM',
            '博看有声',
            '喜马拉雅 · 免费有声',
            'Lit2Go 公版有声书',
          },
        };
        final entries = await books.sources(kind);
        expect(
          entries.where((e) => e.enabled).map((e) => e.source.name),
          unorderedEquals(expected),
        );
        if (!fullChannels && kind != BookKind.audio) {
          expect(entries.length, expected.length);
        }
        final first = entries.firstWhere((e) => e.enabled).source;
        await books.saveSource(first, {'enabled': false});
        await books.ensureCatalog();
        expect((await books.sourceEntry(kind, first.id))!.enabled, isFalse);
        await books.restoreDefaultSources(kind);
        expect((await books.sourceEntry(kind, first.id))!.enabled, isTrue);
      }
      final file = await readBookSourceFile(
        'resources/channels/novels/sources.zip',
      );
      expect(file.issues, isEmpty);
      expect(
        file.sources.every(
          (s) => distributableBookSource(s) && s.kind == BookKind.text,
        ),
        isTrue,
      );
      final candidate = file.sources.firstWhere(
        (s) => s.endpoint.host == 'www.shubang.net',
      );
      if (!fullChannels) {
        await books.store.writeImported([
          (source: candidate, previous: null),
        ], fromCatalog: true);
        await books.store.setSourcesEnabled({candidate.id}, true);
        expect(await books.sourceEntry(BookKind.text, candidate.id), isNull);
        final refresh = await books.importSources([
          candidate,
        ], subscription: Uri.https('example.org', '/sources'));
        expect(refresh.added, 0);
        expect(await books.sourceEntry(BookKind.text, candidate.id), isNull);
        expect((await books.importSources([candidate])).added, 1);
        final item = await books.sourceEntry(BookKind.text, candidate.id);
        expect(item!.enabled, isFalse);
        expect(item.fromCatalog, isFalse);
        expect((await books.importSources([candidate])).duplicates, 1);
      }
      final flagged = BookSource.fromJson({
        'name': '标记',
        'url': 'https://old.example/',
        'kind': 'text',
        'format': 'feed',
        'adultEvidence': true,
      });
      await books.store.writeImported([
        (source: flagged, previous: null),
      ], fromCatalog: true);
      expect(await books.store.source(null, flagged.id), isNull);
      expect(await books.store.read('books_source:${flagged.id}'), isNotNull);
    },
  );
}

void _videoTests() {
  test(
    'legacy video membership is detached without overwriting manual sources or independent subscriptions',
    () async {
      final db = AppDatabase.memory();
      final http = MediaHttpClient();
      final repo = SourceRepository(db);
      final service = SubscriptionService(DocumentClient(http), repo);
      addTearDown(() async {
        await service.close();
        http.close();
        await db.close();
      });
      final old = Uri.parse(
        'https://raw.githubusercontent.com/ZhaoYunxiong/MaccmsResources/main/R18.json',
      );
      final user = Uri.parse('https://user.example/subscription');
      SourceCandidate candidate(String name) => SourceCandidate(
        name: name,
        endpoint: Uri.https('$name.example', '/vod'),
        kind: SourceKind.cms,
        requestedEnabled: true,
      );
      await repo.applySubscription(old, 'MaccmsResources · 成人', '[]', [
        candidate('legacy'),
        candidate('shared'),
      ], enableNew: true);
      await repo.applySubscription(user, '自选', '[]', [
        candidate('shared'),
      ], enableNew: true);
      final manual = await repo.saveManual(
        '保留名称',
        Uri.parse('https://360zy.com/api.php/provide/vod/'),
        headers: {'Referer': 'https://example.com'},
        enabled: false,
      );
      final other = await repo.saveManual(
        '天堂资源',
        Uri.https('custom.example', '/vod'),
        enabled: false,
      );
      final builtins = BuiltinSources(repo);
      await builtins.initialize();
      expect(
        (await repo.subscriptions()).map((r) => r['url']),
        unorderedEquals(['$user', '${BuiltinSources.origin}']),
      );
      expect(
        (await repo.all()).any((s) => s.endpoint.host == 'legacy.example'),
        isFalse,
      );
      expect(
        (await repo.all()).any(
          (s) => s.endpoint.host == 'shared.example' && s.enabled,
        ),
        isTrue,
      );
      final text = await File(
        'resources/channels/video/sources.json',
      ).readAsString();
      final origin = Uri.https('local-import.invalid');
      expect(
        () =>
            SubscriptionService.parser.parse(encodeBookSourceRules([]), origin),
        throwsFormatException,
      );
      expect(
        () => SubscriptionService.parser.parse(
          '{"schema":"zero-player/video-sources","version":1,"sources":[{"kind":"text"}]}',
          origin,
        ),
        throwsFormatException,
      );
      expect(() => parseBookSources(text), throwsFormatException);
      final parsed = SubscriptionService.parser.parse(text, origin);
      expect(parsed.diagnostics, isEmpty);
      expect(parsed.sources.every((s) => s.classification != 'adult'), isTrue);
      final preview = CatalogPreview(origin, text, parsed);
      await service.importLocal(preview, enableNew: true);
      expect((await repo.find(other))!.suppressed, isFalse);
      final count = (await repo.all(includeSuppressed: true)).length;
      await service.importLocal(preview, enableNew: true);
      expect((await repo.all(includeSuppressed: true)).length, count);
      final saved = (await repo.find(manual))!;
      expect(saved.name, '保留名称');
      expect(saved.enabled, isFalse);
      expect(saved.headers, contains('Referer'));
    },
  );
}

void _broadcastTests() {
  test(
    'radio files merge without refreshing, replacing settings or importing private network targets',
    () async {
      final db = AppDatabase.memory();
      final http = MediaHttpClient();
      final radio = RadioRepository(db, DocumentClient(http));
      addTearDown(() async {
        await radio.close();
        http.close();
        await db.close();
      });
      final sample = await File(
        'resources/channels/radio/subscriptions.json',
      ).readAsString();
      expect(await radio.importSubscriptions(sample), 0);
      final other = RadioSubscription(
        name: '音乐',
        url: Uri.https('music.example', '/feed'),
      );
      final text = encodeRadioSubscriptions([other, other]);
      expect(await radio.importSubscriptions(text), 1);
      expect((await radio.subscriptions()).last.enabled, isFalse);
      await radio.setEnabled(other.id, true);
      expect(await radio.importSubscriptions(text), 0);
      expect((await radio.subscriptions()).last.enabled, isTrue);
      final malformed = jsonDecode(text) as Map;
      malformed['subscriptions'][0]['url'] = 'http://127.0.0.1/private';
      await expectLater(
        radio.importSubscriptions(jsonEncode(malformed)),
        throwsFormatException,
      );
      expect(await radio.subscriptions(), hasLength(2));
    },
  );

  test(
    'live M3U and subscription exports round trip through public import paths',
    () async {
      final db = AppDatabase.memory();
      final http = MediaHttpClient();
      final live = LiveRepository(db, DocumentClient(http));
      addTearDown(() async {
        http.close();
        await db.close();
      });
      final text = await File(
        'resources/channels/live/channels.m3u',
      ).readAsString();
      await live.importFile(text);
      final before = await live.channels();
      expect(before, isNotEmpty);
      await live.importFile(text);
      final list = (await live.lists()).single;
      final service = SubscriptionService(
        DocumentClient(http),
        SourceRepository(db),
        live: live,
      );
      addTearDown(service.close);
      final same = LiveCatalogEntry('重复', Uri.parse(list['url'] as String));
      expect(await service.importLiveLists([same], skipExisting: true), 0);
      expect((await live.lists()).single['name'], list['name']);
      expect(await live.channels(), hasLength(before.length));
      await expectLater(
        live.importFile('#EXTM3U\n#EXTINF:-1,坏地址\nrelative.ts'),
        throwsFormatException,
      );
      final json = await File(
        'resources/channels/live/subscriptions.json',
      ).readAsString();
      final catalog = SubscriptionService.parser.parse(
        json,
        Uri.https('local-import.invalid'),
      );
      expect(
        catalog.lives,
        hasLength((jsonDecode(json)['lives'] as List).length),
      );
    },
  );
}

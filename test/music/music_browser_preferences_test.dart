import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/music/application/music_browser.dart';
import 'package:zero_player/features/music/data/music_repository.dart';
import 'package:zero_player/features/music/data/myfreemp3_client.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';
import '../../test_support/publication_catalogue_fixture.dart';
import '../../test_support/supervision_fixture.dart';

void main() {
  test(
    'resume and retry preserve hits and page without repeating successful sources',
    () async {
      final release = Completer<void>();
      var recovered = false;
      await withPublicationCatalogue(
        (fixture) async {
          final http = MediaHttpClient();
          final browser = MusicBrowser(
            MusicRepository(MyFreeMp3Client(DocumentClient(http))),
          );
          final first = Completer<void>();
          browser.addListener(() {
            if (!first.isCompleted && browser.result.tracks.isNotEmpty) {
              first.complete();
            }
          });
          try {
            final search = browser.search('Song', page: 2);
            await first.future.timeout(const Duration(seconds: 5));
            browser.stopSearch();
            await search;
            expect(browser.stopped, isTrue);
            expect(browser.loading, isFalse);
            expect(browser.result.tracks.single.title, 'Song');
            release.complete();
            await browser.resumeSearch();
            expect(browser.completedSources, 5);
            expect(browser.retryableSources, contains('audius'));
            expect(browser.sourceNotice, contains('Audius'));
            recovered = true;
            await browser.retryFailed();
            expect(browser.completedSources, 5);
            expect(browser.retryableSources, isNot(contains('audius')));
            expect(browser.result.tracks.map((t) => t.title), [
              'Song',
              'Song Live',
            ]);
            expect(browser.page, 2);
            expect(
              fixture.requests.where((uri) => uri.host == 'music.163.com'),
              hasLength(1),
            );
            expect(
              fixture.requests.every(
                (uri) => uri.queryParameters['offset'] == '30',
              ),
              isTrue,
            );
            await browser.search(' ');
            expect(browser.completedSources, 0);
            expect(browser.result.tracks, isEmpty);
            expect(browser.retryableSources, isEmpty);
          } finally {
            if (!release.isCompleted) release.complete();
            await browser.close();
            http.close();
          }
        },
        extraHosts: {'music.163.com', 'api.audius.co'},
        respond: (request) async {
          if (request.uri.path == '/api/search/get') {
            request.response.write(
              '{"result":{"songs":[{"id":1,"name":"Song"}]}}',
            );
          } else {
            await release.future;
            if (!recovered) {
              request.response.statusCode = 502;
            } else {
              request.response.write(
                '{"data":[{"id":"abc","title":"Song Live"}]}',
              );
            }
          }
          await request.response.close();
        },
      );
    },
  );

  test(
    'filtered searches explain policy rejection without making a network request',
    () async {
      final guard = SupervisionFixture();
      await guard.configure();
      await guard.authorized(
        SensitiveOperation.supervision,
        () => guard.guard.setEnabled(true),
      );
      await guard.authorized(
        SensitiveOperation.supervision,
        () => guard.guard.updateRules(SupervisionRules(keywords: ['blocked'])),
      );
      final http = MediaHttpClient();
      final browser = MusicBrowser(
        MusicRepository(
          MyFreeMp3Client(DocumentClient(http)),
          policy: guard.policy,
        ),
      );
      addTearDown(() async {
        await browser.close();
        http.close();
        await guard.close();
      });
      await browser.search('blocked');
      expect(browser.error, contains('过滤规则'));
      expect(browser.result.tracks, isEmpty);
      expect(browser.loading, isFalse);
    },
  );
  test(
    'selected channel survives close and cannot be replaced by a late restore',
    () async {
      final db = AppDatabase.memory();
      final http = MediaHttpClient();
      MusicBrowser create() => MusicBrowser(
        MusicRepository(MyFreeMp3Client(DocumentClient(http))),
        db: db,
      );
      await db.write('INSERT INTO app_meta VALUES(?,?)', [
        'music_provider',
        jsonEncode('musicBox'),
      ]);
      final browser = create();
      final restore = browser.load();
      browser.selectProvider('audius');
      await restore;
      expect(browser.provider, 'audius');
      await browser.close();
      final reopened = create();
      await reopened.load();
      expect(reopened.provider, 'audius');
      reopened.selectProvider('not-a-provider');
      expect(reopened.provider, 'audius');
      await reopened.close();
      http.close();
      await db.close();
    },
  );
  test(
    'damaged or obsolete preferences keep the default channel usable',
    () async {
      final db = AppDatabase.memory();
      final http = MediaHttpClient();
      addTearDown(() async {
        http.close();
        await db.close();
      });
      for (final saved in [
        'invalid json',
        jsonEncode('retired-source'),
        '{}',
      ]) {
        await db.write('INSERT OR REPLACE INTO app_meta VALUES(?,?)', [
          'music_provider',
          saved,
        ]);
        final browser = MusicBrowser(
          MusicRepository(MyFreeMp3Client(DocumentClient(http))),
          db: db,
        );
        await browser.load();
        expect(browser.provider, 'all');
        await browser.close();
      }
    },
  );
}

import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/live/data/live_repository.dart';
import '../../test_support/http_test_server.dart';

void main() {
  for (final outcome in ['fresh', 'unrelated', 'error']) {
    test('only a refreshed matching guide can end the search: $outcome', () async {
      final db = AppDatabase.memory();
      final http = MediaHttpClient(allowPrivateNetworks: true);
      final now = DateTime.now().toUtc();
      String time(DateTime date) =>
          '${date.toIso8601String().replaceAll(RegExp('[-:T]'), '').substring(0, 14)} +0000';
      late Uri last;
      final server = await HttpTestServer.start((request) {
        final finalGuide = request.uri.path == last.path;
        if (finalGuide && outcome == 'error') {
          request.response.statusCode = 500;
          return;
        }
        final id = finalGuide && outcome == 'fresh' ? 'one' : 'other';
        request.response.write(
          '<tv><programme channel="$id" start="${time(now)}" stop="${time(now.add(const Duration(hours: 1)))}"><title>New</title></programme></tv>',
        );
      });
      addTearDown(() async {
        http.close();
        await server.close();
        await db.close();
      });
      final live = LiveRepository(db, DocumentClient(http));
      for (final name in ['a', 'b', 'c']) {
        await live.importText(
          name,
          Uri.https('list.test', '/$name'),
          '#EXTM3U x-tvg-url="${server.baseUri}$name.xml"\n#EXTINF:-1 tvg-id="one",频道一\nhttps://media.test/$name.ts',
        );
      }
      final channel = (await live.channels()).single;
      expect(channel.entries, hasLength(3));
      last = Uri.parse(
        (await db.rows('SELECT epg_url FROM live_lists WHERE id=?', [
              channel.entries.last.listId,
            ])).single['epg_url']
            as String,
      );
      await db.write('INSERT INTO epg_programs VALUES (?,?,?,?,?)', [
        last.toString(),
        'one',
        now.millisecondsSinceEpoch,
        now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
        'Old',
      ]);
      expect((await live.schedule(channel)).single.title, 'Old');
      if (outcome == 'fresh') {
        expect((await live.refreshSchedule(channel)).single.title, 'New');
      } else {
        await expectLater(live.refreshSchedule(channel), throwsA(anything));
      }
      expect(server.calls[last.path], 1);
    });
  }
  _emptyAndSanitizedGuidesTests();
}

void _emptyAndSanitizedGuidesTests() {
  test(
    'an empty fetched guide is reported as a failed schedule refresh',
    () async {
      final db = AppDatabase.memory();
      final http = MediaHttpClient(allowPrivateNetworks: true);
      final server = await HttpTestServer.start(
        (request) => request.response.write('<tv></tv>'),
      );
      addTearDown(() async {
        http.close();
        await server.close();
        await db.close();
      });
      final live = LiveRepository(db, DocumentClient(http));
      await live.importText(
        'TV',
        Uri.parse('https://list.test/a'),
        '#EXTM3U x-tvg-url="${server.baseUri}epg.xml"\n#EXTINF:-1 tvg-id="one",频道一\nhttps://media.test/a.ts',
      );
      final channel = (await live.channels()).single;
      await expectLater(live.refreshSchedule(channel), throwsFormatException);
      expect(await live.schedule(channel), isEmpty);
    },
  );
  test(
    'EPG refresh sanitizes titles and notifies both changed tables once',
    () async {
      final db = AppDatabase.memory();
      final http = MediaHttpClient(allowPrivateNetworks: true);
      final now = DateTime.now().toUtc();
      String time(DateTime date) =>
          '${date.toIso8601String().replaceAll(RegExp('[-:T]'), '').substring(0, 14)} +0000';
      final server = await HttpTestServer.start((request) {
        request.response.headers.contentType = ContentType(
          'application',
          'xml',
          charset: 'utf-8',
        );
        request.response.write(
          '<tv><channel id="one"><display-name>Channel</display-name></channel>'
          '<programme channel="one" start="${time(now)}" stop="${time(now.add(const Duration(hours: 1)))}">'
          '<title>&lt;b&gt;Title&lt;/b&gt;${'😀' * 250}</title></programme></tv>',
        );
      });
      final events = <String>[];
      final a = db.changesFor({'app_meta'}).listen((_) => events.add('meta'));
      final b = db
          .changesFor({'epg_programs'})
          .listen((_) => events.add('epg'));
      addTearDown(() async {
        await a.cancel();
        await b.cancel();
        http.close();
        await server.close();
        await db.close();
      });
      await LiveRepository(db, DocumentClient(http)).refreshEpg(server.baseUri);
      await Future<void>.delayed(Duration.zero);
      expect(events, ['meta', 'epg']);
      final title =
          (await db.rows('SELECT title FROM epg_programs')).single['title']
              as String;
      expect(title.runes.length, 200);
      expect(title, startsWith('Title'));
      expect(title, isNot(contains('<b>')));
    },
  );
}

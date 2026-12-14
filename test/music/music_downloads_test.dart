import 'dart:io';
import 'dart:async';
import 'dart:typed_data';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/file_response.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/music/application/music_downloads.dart';
import 'package:zero_player/features/music/data/music_repository.dart';
import 'package:zero_player/features/music/data/myfreemp3_client.dart';
import 'package:zero_player/features/music/domain/music_track.dart';
import 'package:zero_player/features/supervision/application/content_policy.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';
import 'package:zero_player/media/cache/segment_store.dart';
import 'package:zero_player/media/cache/segment_fetcher.dart';
import 'package:zero_player/media/gateway/offline_server.dart';
import '../../test_support/http_test_server.dart';
import '../../test_support/supervision_fixture.dart';

void main() {
  _removalTests();
  test('missing completed entry preserves metadata and intact file', () async {
    final f = await _Fixture.create();
    addTearDown(f.close);
    await f.downloads.download(f.track);
    await f.downloads.idle;
    final path = f.downloads.directory(f.track);
    final before = await path.list().map((file) => file.path).toList();
    final rows = await f.db.rows(
      "SELECT key,value FROM app_meta WHERE key GLOB 'music_download:*'",
    );
    final record = jsonDecode(rows.single['value'] as String) as Map;
    record.remove('entry');
    await f.db.write('UPDATE app_meta SET value=? WHERE key=?', [
      jsonEncode(record),
      rows.single['key'],
    ]);
    await f.downloads.close();
    f.downloads = f.createDownloads();
    await expectLater(f.downloads.open(f.track), throwsFormatException);
    expect(f.downloads.items.single.status, 'complete');
    expect(
      await path.list().map((file) => file.path).toList(),
      unorderedEquals(before),
    );
  });
  test(
    'local search indexes complete downloads across restart and removes stale entries',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.close);
      await f.downloads.download(f.track);
      await f.downloads.idle;
      expect(f.downloads.searchLocal('离线 TEST').single.key, f.track.key);
      expect(f.downloads.searchLocal('other'), isEmpty);
      expect(f.downloads.searchLocal('  '), isEmpty);
      expect(f.downloads.completed(f.track)?.status, 'complete');
      MusicTrack remote({
        Duration duration = Duration.zero,
        String title = '离线测试',
      }) => MusicTrack(
        id: 'remote',
        title: title,
        artist: 'TEST',
        url: f.track.url,
        provider: 'netease',
        duration: duration,
        fetchedAt: DateTime.now(),
      );
      expect(f.downloads.localFor(remote())?.track.key, f.track.key);
      expect(f.downloads.localFor(remote(title: '离线测试 Live')), isNull);
      await f.downloads.close();
      f.downloads = f.createDownloads();
      await f.downloads.load();
      expect(f.downloads.searchLocal('离线').single.key, f.track.key);
      final local = await f.downloads.open(f.track);
      expect(local, isNotNull);
      local!.close();
      await f.downloads.remove(f.track);
      expect(f.downloads.completed(f.track), isNull);
      expect(f.downloads.searchLocal('离线'), isEmpty);
    },
  );
  _recoveryTests();
  _downloadTests();
  _queueTests();
  _quotaResumeTests();
  _downloadPolicyTest();
  _concurrentRegistrationTest();
}

MusicTrack _other(_Fixture f, String id) => MusicTrack(
  id: id,
  title: id,
  artist: '',
  url: f.track.url,
  fetchedAt: DateTime.now(),
);

void _concurrentRegistrationTest() {
  test('four writers share the first scan of a 500 item queue', () async {
    final config = SupervisionFixture();
    await config.load();
    addTearDown(config.close);
    await config.settings.update({'musicDownloads': 4});
    final f = await _Fixture.create(policy: config.policy);
    addTearDown(f.close);
    await f.downloads.load();
    f.downloads.items = [
      for (var i = 0; i < 496; i++)
        MusicDownload(_other(f, 'stored-$i'), 'paused', 0),
    ];
    final previous = PerformanceCounters.enabled;
    addTearDown(() {
      PerformanceCounters.enabled = previous;
      PerformanceCounters.reset();
    });
    PerformanceCounters.enabled = true;
    PerformanceCounters.reset();
    final allStarted = Completer<void>();
    var active = 0;
    f.beforeValidation = () async {
      if (++active == 4) allStarted.complete();
      await allStarted.future.timeout(const Duration(seconds: 5));
    };
    await Future.wait([
      for (var i = 0; i < 4; i++) f.downloads.download(_other(f, 'new-$i')),
    ]);
    await f.downloads.idle;
    expect(f.downloads.items, hasLength(500));
    expect(
      f.downloads.items.where((d) => d.status == 'complete'),
      hasLength(4),
    );
    final counts = PerformanceCounters.snapshot();
    expect(counts['music.downloads.pin_batches'], 1);
    expect(counts['music.downloads.directory_scans'], 1);
  });

  test('concurrent enqueue shares the last available task slot', () async {
    final f = await _Fixture.create();
    addTearDown(f.close);
    await f.downloads.load();
    f.downloads.items = [
      for (var i = 0; i < 499; i++)
        MusicDownload(_other(f, 'stored-$i'), 'paused', 0),
    ];
    f.resolver = (track, token) async => throw const FormatException('fixture');
    final first = _other(f, 'first');
    final second = _other(f, 'second');
    await Future.wait([
      f.downloads.download(first),
      expectLater(f.downloads.download(second), throwsFormatException),
    ]);
    await f.downloads.idle;
    expect(f.downloads.items, hasLength(500));
    expect(f.downloads.items.last.track.key, first.key);
  });
}

void _removalTests() {
  test('rejected metadata deletion leaves the playable file intact', () async {
    final f = await _Fixture.create();
    addTearDown(f.close);
    await f.downloads.download(f.track);
    await f.downloads.idle;
    await f.db.customStatement(
      "CREATE TRIGGER reject_music BEFORE DELETE ON app_meta WHEN old.key GLOB 'music_download:*' BEGIN SELECT RAISE(ABORT,'fixture'); END",
    );
    await expectLater(f.downloads.remove(f.track), throwsException);
    expect(await f.downloads.directory(f.track).exists(), isTrue);
    await f.downloads.close();
    f.downloads = f.createDownloads();
    final session = await f.downloads.open(f.track);
    expect(session, isNotNull);
    session!.close();
  });
  test(
    'interrupted cleanup resumes on restart and can download again',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.close);
      await f.downloads.download(f.track);
      await f.downloads.idle;
      final key = f.downloads.id(f.track);
      final dir = f.downloads.directory(f.track);
      await f.downloads.close();
      await f.db.write("UPDATE app_meta SET key=?,value='1' WHERE key=?", [
        'music_cleanup:$key',
        'music_download:$key',
      ]);
      f.downloads = f.createDownloads();
      await f.downloads.load();
      expect(f.downloads.completed(f.track), isNull);
      expect(await dir.exists(), isFalse);
      await f.downloads.download(f.track);
      await f.downloads.idle;
      expect(f.downloads.completed(f.track), isNotNull);
    },
  );
  test('deferred cleanup after file deletion is idempotent', () async {
    final f = await _Fixture.create();
    addTearDown(f.close);
    await f.downloads.download(f.track);
    await f.downloads.idle;
    await f.db.customStatement(
      "CREATE TRIGGER reject_cleanup BEFORE DELETE ON app_meta WHEN old.key GLOB 'music_cleanup:*' BEGIN SELECT RAISE(ABORT,'fixture'); END",
    );
    await expectLater(f.downloads.remove(f.track), throwsException);
    expect(f.downloads.completed(f.track), isNull);
    await f.downloads.close();
    await f.db.customStatement('DROP TRIGGER reject_cleanup');
    f.downloads = f.createDownloads();
    await f.downloads.load();
    expect(f.downloads.items, isEmpty);
    expect(
      await f.db.rows(
        "SELECT * FROM app_meta WHERE key GLOB 'music_cleanup:*'",
      ),
      isEmpty,
    );
  });
}

void _queueTests() {
  test(
    'music download slots are independent and pause releases one slot',
    () async {
      final config = SupervisionFixture();
      await config.load();
      await config.settings.update({'musicDownloads': 2, 'musicSearch': 1});
      final f = await _Fixture.create(policy: config.policy);
      final gates = <String, Completer<void>>{};
      final second = Completer<void>(), third = Completer<void>();
      var active = 0, peak = 0;
      f.resolver = (track, token) async {
        final gate = gates[track.id] = Completer<void>();
        final unlink = token.listen(() {
          if (!gate.isCompleted) gate.complete();
        });
        active++;
        if (active > peak) peak = active;
        if (gates.length == 2) second.complete();
        if (gates.length == 3) third.complete();
        try {
          await gate.future;
          token.check();
          return track;
        } finally {
          active--;
          unlink();
        }
      };
      addTearDown(() async {
        await f.close();
        await config.close();
      });
      await f.downloads.download(f.track);
      await f.downloads.download(_other(f, 'second'));
      await f.downloads.download(_other(f, 'third'));
      await second.future.timeout(const Duration(seconds: 3));
      expect(gates.length, 2);
      await f.downloads.pause(f.track);
      await third.future.timeout(const Duration(seconds: 3));
      for (final gate in gates.values) {
        if (!gate.isCompleted) gate.complete();
      }
      await f.downloads.idle;
      expect(peak, 2);
      expect(
        f.downloads.items.where((i) => i.status == 'complete'),
        hasLength(2),
      );
    },
  );

  test('parallel downloads cannot both claim the last free bytes', () async {
    final config = SupervisionFixture();
    await config.load();
    await config.settings.update({'musicDownloads': 2});
    final f = await _Fixture.create(policy: config.policy, total: 9000);
    addTearDown(() async {
      await f.close();
      await config.close();
    });
    await f.downloads.download(f.track);
    await f.downloads.download(_other(f, 'other'));
    await f.downloads.idle;
    expect(
      f.downloads.items.map((i) => i.status),
      unorderedEquals(['complete', 'failed']),
    );
  });

  _pauseAndCleanupTests();
}

void _pauseAndCleanupTests() {
  test(
    'queued pause and removal finish without waiting for another download; replacement is not lost',
    () async {
      final f = await _Fixture.create();
      final entered = Completer<void>(), release = Completer<void>();
      f.resolver = (track, token) async {
        if (track.id == f.track.id) {
          entered.complete();
          await release.future;
        }
        return track;
      };
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await f.close();
      });
      final paused = _other(f, 'paused'), removed = _other(f, 'removed');
      await f.downloads.download(f.track);
      await entered.future;
      await f.downloads.download(paused);
      await f.downloads.download(removed);
      await f.downloads.pause(paused).timeout(const Duration(seconds: 1));
      await f.downloads.remove(removed).timeout(const Duration(seconds: 1));
      await f.downloads.download(paused);
      await f.downloads.download(paused);
      release.complete();
      await f.downloads.idle;
      expect(f.downloads.items, hasLength(2));
      expect(
        f.downloads.items.every((item) => item.status == 'complete'),
        isTrue,
      );
      expect(f.server.calls['/audio.wav'], 2);
      expect(await f.downloads.directory(removed).exists(), isFalse);
    },
  );
  test(
    'pausing an active task does not wait for a later queued task',
    () async {
      final f = await _Fixture.create();
      final entered = Completer<void>(),
          release = Completer<void>(),
          otherRelease = Completer<void>();
      f.resolver = (track, token) async {
        if (track.id == f.track.id) {
          entered.complete();
          final unlink = token.listen(() {
            if (!release.isCompleted) release.complete();
          });
          try {
            await release.future;
            token.check();
          } finally {
            unlink();
          }
        } else {
          await otherRelease.future;
        }
        return track;
      };
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        if (!otherRelease.isCompleted) otherRelease.complete();
        await f.close();
      });
      await f.downloads.download(f.track);
      await entered.future;
      await f.downloads.download(_other(f, 'later'));
      await f.downloads.pause(f.track).timeout(const Duration(seconds: 1));
      expect(
        f.downloads.items.firstWhere((i) => i.track.key == f.track.key).status,
        'paused',
      );
      otherRelease.complete();
      await f.downloads.idle;
      expect(
        f.downloads.items.firstWhere((i) => i.track.id == 'later').status,
        'complete',
      );
    },
  );
}

void _downloadPolicyTest() {
  test('policy notifications pause only the affected tracks', () async {
    final policy = SupervisionFixture();
    await policy.configure();
    final f = await _Fixture.create(policy: policy.policy);
    final resolving = Completer<CancellationToken>();
    f.resolver = (track, token) async {
      if (track.key == f.track.key) {
        final stopped = Completer<void>();
        final unlink = token.listen(stopped.complete);
        resolving.complete(token);
        try {
          await stopped.future;
          token.check();
        } finally {
          unlink();
        }
      }
      return track;
    };
    addTearDown(() async {
      await f.close();
      await policy.close();
    });
    await f.downloads.download(f.track);
    final token = await resolving.future;
    final unaffected = _other(f, 'allowed');
    await f.downloads.download(unaffected);
    policy.policy.refresh();
    expect(token.isCancelled, isFalse);
    await policy.authorized(
      SensitiveOperation.supervision,
      () =>
          policy.guard.updateRules(SupervisionRules(keywords: [f.track.title])),
    );
    await f.downloads.idle;
    expect(token.isCancelled, isTrue);
    expect(f.downloads.items.first.status, 'paused');
    expect(f.downloads.completed(unaffected), isNotNull);
  });

  test(
    'offline library can load again after a temporary query error',
    () async {
      final f = await _Fixture.create();
      addTearDown(f.close);
      await f.db.customStatement(
        'ALTER TABLE app_meta RENAME TO fixture_app_meta',
      );
      await expectLater(f.downloads.load(), throwsException);
      await f.db.customStatement(
        'ALTER TABLE fixture_app_meta RENAME TO app_meta',
      );
      await f.downloads.load();
      expect(f.downloads.items, isEmpty);
    },
  );
}

void _quotaResumeTests() {
  for (final otherBytes in [0, 5000]) {
    test(
      'resume counts retained partial bytes once with $otherBytes bytes of other files',
      () async {
        final f = await _Fixture.create(limit: 10000, total: 10000);
        addTearDown(f.close);
        final dir = f.downloads.directory(f.track);
        await dir.create(recursive: true);
        await File(
          '${dir.path}/audio.wav.part',
        ).writeAsBytes((await f.audio.readAsBytes()).take(4096).toList());
        await File('${dir.path}/mp4-state.json').writeAsString(
          jsonEncode({
            'uri': f.track.url.toString(),
            'etag': '"music-fixture"',
            'total': 8044,
          }),
        );
        if (otherBytes > 0) {
          await File(
            '${dir.parent.path}/other.keep',
          ).writeAsBytes(List.filled(otherBytes, 0));
        }
        await f.downloads.download(f.track);
        await f.downloads.idle;
        expect(
          f.downloads.items.single.status,
          otherBytes == 0 ? 'complete' : 'failed',
        );
        expect(f.ranges, ['bytes=4096-']);
        var retained = 0;
        await for (final file in f.downloads.root.list(recursive: true)) {
          if (file is File) retained += await file.length();
        }
        expect(retained, lessThanOrEqualTo(10000));
      },
    );
  }
}

void _recoveryTests() {
  test(
    'interrupted task recovery stays paused after later updates and can resume',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      await fixture.db.write('INSERT INTO app_meta VALUES(?,?)', [
        'music_download:${fixture.downloads.id(fixture.track)}',
        jsonEncode({
          'track': fixture.track.toJson(),
          'status': 'downloading',
          'bytes': 0,
          'entry': null,
          'error': null,
        }),
      ]);
      await fixture.downloads.load();
      expect(fixture.downloads.items.single.status, 'paused');
      final other = MusicTrack(
        id: 'other',
        title: 'other',
        artist: '',
        url: fixture.track.url,
        fetchedAt: DateTime.now(),
      );
      await fixture.downloads.download(other);
      await fixture.downloads.idle;
      expect(
        fixture.downloads.items
            .firstWhere((i) => i.track.key == fixture.track.key)
            .status,
        'paused',
      );
      await fixture.downloads.download(fixture.track);
      await fixture.downloads.idle;
      expect(
        fixture.downloads.items.every((i) => i.status == 'complete'),
        isTrue,
      );
    },
  );
}

void _downloadTests() {
  test(
    'download is verified, works offline after restart, rejects tampering and protects active files',
    () async {
      final fixture = await _Fixture.create();
      addTearDown(fixture.close);
      await fixture.downloads.download(fixture.track);
      await fixture.downloads.idle;
      expect(fixture.downloads.items.single.status, 'complete');
      expect(fixture.server.calls['/audio.wav'], 1);
      await fixture.downloads.close();
      fixture.downloads = fixture.createDownloads();
      final session = await fixture.downloads.open(fixture.track);
      expect(session, isNotNull);
      final client = HttpClient();
      final request = await client.getUrl(session!.uri);
      final response = await request.close();
      final bytes = await response.fold<List<int>>([], (a, b) => a..addAll(b));
      client.close(force: true);
      expect(bytes.length, fixture.audio.lengthSync());
      expect(
        fixture.server.calls['/audio.wav'],
        1,
        reason: 'offline playback must not access origin',
      );
      await expectLater(
        fixture.downloads.remove(fixture.track),
        throwsFormatException,
      );
      session.close();
      final item = fixture.downloads.items.single;
      await File(
        '${fixture.downloads.directory(fixture.track).path}/${item.entry}',
      ).writeAsString('tampered');
      await expectLater(
        fixture.downloads.open(fixture.track),
        throwsA(isA<FileSystemException>()),
      );
      await fixture.downloads.remove(fixture.track);
      expect(fixture.downloads.items, isEmpty);
    },
  );
  test(
    'capacity limits fail safely and a non-downloadable source is rejected',
    () async {
      final fixture = await _Fixture.create(limit: 64);
      addTearDown(fixture.close);
      await fixture.downloads.download(fixture.track);
      await fixture.downloads.idle;
      expect(fixture.downloads.items.single.status, 'failed');
      expect(await fixture.downloads.open(fixture.track), isNull);
      final blocked = MusicTrack(
        id: 'blocked',
        title: 'blocked',
        artist: '',
        url: fixture.track.url,
        fetchedAt: DateTime.now(),
        downloadable: false,
      );
      await expectLater(
        fixture.downloads.download(blocked),
        throwsFormatException,
      );
      for (final provider in ['qqmp3', 'lxHyw']) {
        await expectLater(
          fixture.downloads.download(
            MusicTrack(
              id: 'restricted',
              title: 'restricted',
              artist: '',
              url: fixture.track.url,
              fetchedAt: DateTime.now(),
              provider: provider,
              downloadable: true,
            ),
          ),
          throwsFormatException,
        );
      }
    },
  );
}

final class _Fixture {
  late Directory root;
  late File audio;
  late HttpTestServer server;
  final db = AppDatabase.memory();
  final http = MediaHttpClient(allowPrivateNetworks: true);
  late SegmentStore store;
  late OfflineServer offline;
  late MusicRepository repository;
  late MusicTrack track;
  late MusicDownloads downloads;
  int limit = 1024 * 1024;
  int total = 1024 * 1024 * 1024;
  final ranges = <String?>[];
  Future<void> Function()? beforeValidation;
  Future<MusicTrack> Function(MusicTrack, CancellationToken)? resolver;
  static Future<_Fixture> create({
    int limit = 1024 * 1024,
    int total = 1024 * 1024 * 1024,
    ContentPolicy? policy,
  }) async {
    final fixture = _Fixture()
      ..limit = limit
      ..total = total;
    fixture.root = await Directory.systemTemp.createTemp('music-offline-');
    fixture.audio = File('${fixture.root.path}/input.wav');
    final bytes = Uint8List(8044);
    final data = ByteData.sublistView(bytes);
    void ascii(int offset, String value) {
      for (var i = 0; i < value.length; i++) {
        bytes[offset + i] = value.codeUnitAt(i);
      }
    }

    ascii(0, 'RIFF');
    data.setUint32(4, 8036, Endian.little);
    ascii(8, 'WAVEfmt ');
    data.setUint32(16, 16, Endian.little);
    data.setUint16(20, 1, Endian.little);
    data.setUint16(22, 1, Endian.little);
    data.setUint32(24, 8000, Endian.little);
    data.setUint32(28, 16000, Endian.little);
    data.setUint16(32, 2, Endian.little);
    data.setUint16(34, 16, Endian.little);
    ascii(36, 'data');
    data.setUint32(40, 8000, Endian.little);
    await fixture.audio.writeAsBytes(bytes);
    fixture.server = await HttpTestServer.start((request) {
      fixture.ranges.add(request.headers.value('range'));
      request.response.headers.set('etag', '"music-fixture"');
      return serveLocalFile(request, fixture.audio, contentType: 'audio/wav');
    });
    fixture.store = SegmentStore(Directory('${fixture.root.path}/segments'));
    fixture.offline = OfflineServer(fixture.store);
    fixture.repository = MusicRepository(
      MyFreeMp3Client(DocumentClient(fixture.http)),
      policy: policy,
    );
    fixture.track = MusicTrack(
      id: 'fixture',
      title: '离线测试',
      artist: 'test',
      url: fixture.server.baseUri.resolve('audio.wav'),
      fetchedAt: DateTime.now(),
    );
    fixture.downloads = fixture.createDownloads();
    return fixture;
  }

  MusicDownloads createDownloads() => MusicDownloads(
    db,
    Directory('${root.path}/downloads'),
    repository,
    http,
    SegmentFetcher(store, http),
    offline,
    maxBytes: limit,
    totalBytes: total,
    resolve: (track, token) async =>
        await resolver?.call(track, token) ?? track,
    validate: (file, token) async {
      await beforeValidation?.call();
      expect(await file.length(), await audio.length());
    },
  );
  Future<void> close() async {
    await downloads.close();
    await offline.close();
    http.close();
    await server.close();
    await db.close();
    await root.delete(recursive: true);
  }
}

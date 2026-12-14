import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/reader_local_speech.dart';
import 'package:zero_player/features/books/application/reader_speech_clip_output.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/playback/domain/player_engine.dart';
import 'package:zero_player/media/cache/segment_store.dart';
import 'package:zero_player/media/gateway/offline_server.dart';

import '../../test_support/fake_player_engine.dart';
import '../../test_support/local_voice_fixture.dart';

final _book = Book(
  'speech-fixture',
  BookKind.text,
  '声音夹具',
  '',
  Uri.https('fixture.test', '/voice'),
);

void main() {
  test(
    'replay survives restart and changes of display version use a new clip',
    _replay,
  );
  test(
    'cancelled synthesis cannot publish audio and vault migration hides old clips',
    _revocation,
  );
  test('only a validated signed PCM clip can use the sentence output', () {
    final bytes = sampleSpeechWave();
    expect(
      ReaderSpeechClip.fromWave(bytes).duration,
      const Duration(milliseconds: 700),
    );
    bytes[34] = 8;
    expect(() => ReaderSpeechClip.fromWave(bytes), throwsFormatException);
  });
  test(
    'cancelling playback clears the current clip before the next begins',
    _player,
  );
  test(
    'a fast clip can finish with playback position before its start snapshot',
    _shortClipCompletion,
  );
  test(
    'the device budget evicts old unpinned clips and retains an offline book',
    _space,
  );
  test(
    'the native waveform URL supports ranges and is revoked after use',
    () async {
      final root = await Directory.systemTemp.createTemp('speech-http-');
      final gateway = OfflineServer(SegmentStore(root));
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await gateway.close();
        await root.delete(recursive: true);
      });
      final bytes = sampleSpeechWave();
      final session = await gateway.openAudioBytes(bytes);
      expect(gateway.isRegisteredResource(session.uri), isTrue);
      final request = await client.getUrl(session.uri);
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-3');
      final response = await request.close();
      expect(response.statusCode, HttpStatus.partialContent);
      expect(
        response.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 0-3/${bytes.length}',
      );
      expect(await response.expand((part) => part).toList(), 'RIFF'.codeUnits);

      final browser = await client.getUrl(session.uri);
      browser.headers.set('origin', 'https://fixture.test');
      final denied = await browser.close();
      expect(denied.statusCode, HttpStatus.notFound);
      await denied.drain<void>();

      session.close();
      expect(gateway.isRegisteredResource(session.uri), isFalse);
      final expired = await (await client.getUrl(session.uri)).close();
      expect(expired.statusCode, HttpStatus.notFound);
      await expired.drain<void>();
    },
  );
}

Future<void> _space() async {
  final store = BookStore(AppDatabase.memory());
  addTearDown(() => _closeStore(store));
  final provider = FakeBookSpeechProvider();
  final other = Book(
    'speech-fixture',
    BookKind.text,
    '独立样书',
    '',
    Uri.https('fixture.test', '/other'),
  );
  var available = 1 << 30;
  final cache = ReaderLocalSpeechCache(
    store,
    provider,
    maxStoredBytes: 66000,
    freeSpace: () async => available,
  );
  Future<ReaderSpeechClip> getClip(Book book, String sentence) => cache.obtain(
    book: book,
    displayVersion: 'v1',
    sentence: sentence,
    token: CancellationToken(),
    check: () {},
  );
  await getClip(_book, '需要离线保留。');
  await cache.keepOffline(_book, true, () {});
  await getClip(other, '第一个未固定句子。');
  await getClip(other, '第二个未固定句子。');
  final kept = await cache.usage(book: _book, check: () {});
  expect(kept.keepOffline, isTrue);
  expect(kept.bookBytes, greaterThan(0));
  expect(kept.storedBytes, lessThanOrEqualTo(kept.limitBytes));
  await getClip(_book, '需要离线保留。');
  await getClip(other, '第二个未固定句子。');
  expect(provider.calls, hasLength(3));
  await getClip(other, '第一个未固定句子。');
  expect(provider.calls, hasLength(4));

  available = 32 << 20;
  final low = await cache.usage(check: () {});
  expect(low.limitBytes, 0);
  await getClip(_book, '需要离线保留。');
  expect(provider.calls, hasLength(4));
  await getClip(other, '低空间时临时播放。');
  await getClip(other, '低空间时临时播放。');
  expect(provider.calls, hasLength(6));
  expect((await cache.usage(check: () {})).storedBytes, low.storedBytes);
  await cache.clearBook(_book, () {});
  final cleared = await cache.usage(book: _book, check: () {});
  expect(cleared.bookBytes, 0);
  expect(cleared.storedBytes, greaterThan(0));

  available = 1 << 30;
  await cache.clearBook(other, () {});
  await getClip(other, '最近复读。');
  await getClip(other, '早先播放。');
  await getClip(other, '最近复读。');
  await getClip(other, '最后播放。');
  await getClip(other, '最近复读。');
  expect(provider.calls, hasLength(9));
  await getClip(other, '早先播放。');
  expect(provider.calls, hasLength(10));
}

Future<void> _replay() async {
  final root = await Directory.systemTemp.createTemp('speech-cache-');
  addTearDown(() => root.delete(recursive: true));
  final file = File('${root.path}/voice.sqlite');
  final provider = FakeBookSpeechProvider();
  final first = BookStore(AppDatabase(file));
  try {
    await _speech(ReaderLocalSpeechCache(first, provider));
  } finally {
    await _closeStore(first);
  }
  final reopened = BookStore(AppDatabase(file));
  addTearDown(() => _closeStore(reopened));
  final cache = ReaderLocalSpeechCache(reopened, provider);
  expect((await _speech(cache)).bytes, sampleSpeechWave());
  expect(provider.calls, ['原文一。']);
  await _speech(cache, version: 'changed');
  expect(provider.calls, ['原文一。', '原文一。']);
}

Future<void> _revocation() async {
  final store = BookStore(AppDatabase.memory());
  addTearDown(() => _closeStore(store));
  await store.saveBook(_book, favorite: true);
  final entered = Completer<void>();
  final pending = Completer<Uint8List>();
  final delayed = FakeBookSpeechProvider(
    render: (_, _) async {
      entered.complete();
      return pending.future;
    },
  );
  final token = CancellationToken();
  final waiting = expectLater(
    _speech(ReaderLocalSpeechCache(store, delayed), token: token),
    throwsA(isA<RequestCancelled>()),
  );
  await entered.future;
  token.cancel();
  pending.complete(sampleSpeechWave());
  await waiting;
  expect(
    await store.db.rows(
      "SELECT 1 FROM app_meta WHERE key GLOB 'books_speech_clip:*'",
    ),
    isEmpty,
  );

  final safe = ReaderLocalSpeechCache(store, FakeBookSpeechProvider());
  await _speech(safe);
  await safe.keepOffline(_book, true, () {});
  await store.vault.create('voice-test-password');
  await store.moveToVault(_book);
  store.vault.lock();
  expect(
    await store.db.rows(
      "SELECT 1 FROM app_meta WHERE key GLOB 'books_speech_clip:*'",
    ),
    isEmpty,
  );
  final encrypted = await store.db.rows(
    'SELECT value FROM app_meta WHERE key GLOB ?',
    ['${BookVault.dataPrefix}books_speech_clip:*'],
  );
  expect(encrypted, hasLength(1));
  expect(
    await store.db.rows(
      "SELECT 1 FROM app_meta WHERE key GLOB 'books_speech_keep:*'",
    ),
    isEmpty,
  );
  await expectLater(_speech(safe), throwsA(isA<RequestCancelled>()));
  expect(await store.vault.unlock('voice-test-password'), isTrue);
  expect((await safe.usage(book: _book, check: () {})).keepOffline, isTrue);
}

Future<void> _player() async {
  final root = await Directory.systemTemp.createTemp('speech-loopback-');
  addTearDown(() => root.delete(recursive: true));
  final gateway = OfflineServer(SegmentStore(root));
  final engine = FakePlayerEngine();
  final reopened = FakePlayerEngine();
  var players = 0;
  final output = ReaderSpeechClipOutput(
    gateway,
    () => players++ == 0 ? engine : reopened,
  );
  addTearDown(() async {
    await output.close();
    await gateway.close();
  });
  final token = CancellationToken();
  final started = Completer<void>();
  final wave = ReaderSpeechClip.fromWave(sampleSpeechWave());
  final halted = expectLater(
    output.play(wave, token, token.check, started.complete),
    throwsA(isA<RequestCancelled>()),
  );
  await started.future.timeout(const Duration(seconds: 4));
  token.cancel();
  await halted;
  expect(engine.snapshot.playing, isFalse);
  final resumed = Completer<void>();
  final next = CancellationToken();
  final finish = output.play(wave, next, next.check, resumed.complete);
  await resumed.future.timeout(const Duration(seconds: 4));
  engine.emit(const PlaybackSnapshot(completed: true));
  await finish;
  expect(engine.opens, 2);
  expect(engine.snapshot.playing, isFalse);
  await output.releasePlayer();
  expect(engine.changes.isClosed, isTrue);
  final restored = Completer<void>();
  final replay = CancellationToken();
  final afterRelease = output.play(
    wave,
    replay,
    replay.check,
    restored.complete,
  );
  await restored.future.timeout(const Duration(seconds: 4));
  reopened.emit(const PlaybackSnapshot(completed: true));
  await afterRelease;
  expect(reopened.opens, 1);
  expect(players, 2);
}

Future<void> _shortClipCompletion() async {
  final root = await Directory.systemTemp.createTemp('speech-short-clip-');
  final gateway = OfflineServer(SegmentStore(root));
  final clip = ReaderSpeechClip.fromWave(sampleSpeechWave(milliseconds: 230));
  final active = CancellationToken();
  late final FakePlayerEngine engine;
  engine = FakePlayerEngine(
    initialDuration: clip.duration,
    onOpen: () async {
      engine.emit(
        PlaybackSnapshot(
          position: clip.duration,
          duration: clip.duration,
          completed: true,
        ),
      );
    },
  );
  final output = ReaderSpeechClipOutput(gateway, () => engine);
  try {
    var highlights = 0;
    await output
        .play(clip, active, active.check, () => highlights++)
        .timeout(const Duration(seconds: 2));
    expect(highlights, 0);
    expect(engine.opens, 1);
  } finally {
    active.cancel();
    await output.close();
    await gateway.close();
    await root.delete(recursive: true);
  }
}

Future<ReaderSpeechClip> _speech(
  ReaderLocalSpeechCache cache, {
  String version = 'initial',
  CancellationToken? token,
}) => cache.obtain(
  book: _book,
  displayVersion: version,
  sentence: '原文一。',
  token: token ?? CancellationToken(),
  check: () {},
);

Future<void> _closeStore(BookStore store) async {
  store.vault.dispose();
  await store.db.close();
}

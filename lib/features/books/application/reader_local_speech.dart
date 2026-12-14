import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/persistence/metadata_domain.dart';
import '../data/book_store.dart';
import '../data/book_vault.dart';
import '../domain/book.dart';
import '../domain/book_text_version.dart';

typedef LocalBookVoice = ({String id, String label});
typedef ReaderSpeechCacheUsage = ({
  int storedBytes,
  int limitBytes,
  int bookBytes,
  bool keepOffline,
});

/// The implementation synthesizes PCM in the app process. A remote speech
/// service has to acquire its own external-sharing authorization.
abstract interface class LocalBookSpeechProvider {
  String get id;
  LocalBookVoice get voice;

  Future<Uint8List> synthesize(String sentence, CancellationToken token);
}

final class ReaderSpeechCacheMiss implements Exception {
  const ReaderSpeechCacheMiss();
}

final class ReaderSpeechClip {
  ReaderSpeechClip._(this.bytes, this.duration);

  final Uint8List bytes;
  final Duration duration;
  static const maxBytes = 512 << 10;

  factory ReaderSpeechClip.fromWave(Uint8List bytes) {
    const invalid = FormatException('本机合成返回的 PCM 音频无效');
    if (bytes.length <= 44 || bytes.length > maxBytes) throw invalid;
    final header = ByteData.sublistView(bytes);
    final channels = header.getUint16(22, Endian.little);
    final sampleRate = header.getUint32(24, Endian.little);
    final dataBytes = bytes.length - 44;
    final sampleBytes = channels * 2;
    final byteRate = sampleRate * sampleBytes;
    if (header.getUint32(0) != 0x52494646 || // RIFF
        header.getUint32(4, Endian.little) != bytes.length - 8 ||
        header.getUint32(8) != 0x57415645 || // WAVE
        header.getUint32(12) != 0x666d7420 || // fmt
        header.getUint32(16, Endian.little) != 16 ||
        header.getUint16(20, Endian.little) != 1 ||
        (channels != 1 && channels != 2) ||
        sampleRate < 8000 ||
        sampleRate > 48000 ||
        header.getUint32(28, Endian.little) != byteRate ||
        header.getUint16(32, Endian.little) != sampleBytes ||
        header.getUint16(34, Endian.little) != 16 ||
        header.getUint32(36) != 0x64617461 || // data
        header.getUint32(40, Endian.little) != dataBytes ||
        dataBytes % sampleBytes != 0) {
      throw invalid;
    }
    return ReaderSpeechClip._(
      Uint8List.fromList(bytes).asUnmodifiableView(),
      Duration(
        microseconds: dataBytes * Duration.microsecondsPerSecond ~/ byteRate,
      ),
    );
  }
}

final class ReaderLocalSpeechCache {
  ReaderLocalSpeechCache(
    BookStore store,
    LocalBookSpeechProvider provider, {
    int maxStoredBytes = 16 << 20,
    Future<int> Function()? freeSpace,
  }) : this.shared(
         ReaderSpeechCache(
           store,
           maxStoredBytes: maxStoredBytes,
           freeSpace: freeSpace,
         ),
         provider,
       );

  ReaderLocalSpeechCache.shared(this.cache, this.provider) {
    final name = RegExp(r'^[a-zA-Z0-9._-]{1,96}$');
    if (!name.hasMatch(provider.id) ||
        !name.hasMatch(provider.voice.id) ||
        provider.voice.label.trim().isEmpty) {
      throw const FormatException('本机合成服务配置无效');
    }
  }

  final ReaderSpeechCache cache;
  final LocalBookSpeechProvider provider;

  Future<ReaderSpeechCacheUsage> usage({
    Book? book,
    required void Function() check,
  }) => cache.usage(book: book, check: check);

  Future<void> keepOffline(Book book, bool keep, void Function() check) =>
      cache.keepOffline(book, keep, check);

  Future<void> clearBook(Book book, void Function() check) =>
      cache.clearBook(book, check);

  Future<ReaderSpeechClip> readCached({
    required Book book,
    required String displayVersion,
    required String sentence,
    required void Function() check,
  }) async =>
      await cache.readClip(book, _identity(displayVersion, sentence), check) ??
      (throw const ReaderSpeechCacheMiss());

  Future<ReaderSpeechClip> obtain({
    required Book book,
    required String displayVersion,
    required String sentence,
    required CancellationToken token,
    required void Function() check,
  }) async {
    if (sentence.trim().isEmpty || sentence.length > 900) {
      throw const FormatException('请选择可朗读的一段正文');
    }
    return cache.obtain(
      book: book,
      identity: _identity(displayVersion, sentence),
      token: token,
      check: check,
      synthesize: () async =>
          ReaderSpeechClip.fromWave(await provider.synthesize(sentence, token)),
    );
  }

  String _identity(String displayVersion, String sentence) => versionTextDigest(
    jsonEncode([provider.id, provider.voice.id, displayVersion, sentence]),
  );
}

final class ReaderSpeechCache {
  ReaderSpeechCache(
    this.store, {
    this.maxStoredBytes = 16 << 20,
    this.freeSpace,
  }) {
    if (maxStoredBytes < 0) throw const FormatException('朗读缓存容量无效');
  }

  final BookStore store;
  final int maxStoredBytes;
  final Future<int> Function()? freeSpace;
  static const _prefix = 'books_speech_clip:';
  static const _keepPrefix = 'books_speech_keep:';
  static const _freeReserve = 64 << 20;
  final _cleared = <String, int>{};
  final _pending = <String, Future<ReaderSpeechClip>>{};

  int clearRevision(Book book) => _cleared[book.id] ?? 0;

  Future<int> _limit() async {
    final available = freeSpace;
    if (available == null) return maxStoredBytes;
    try {
      final free = await available();
      return ((free - _freeReserve) ~/ 32).clamp(0, maxStoredBytes);
    } on Exception {
      return 0;
    }
  }

  Future<ReaderSpeechCacheUsage> usage({
    Book? book,
    required void Function() check,
  }) async {
    check();
    final capacity = await _limit();
    final stored = await _bytes(_prefix);
    if (book == null) {
      check();
      return (
        storedBytes: stored,
        limitBytes: capacity,
        bookBytes: 0,
        keepOffline: false,
      );
    }
    final scope = await _capture(book, check);
    final bytes = await _bytes('${scope.prefix}$_prefix${book.id}:');
    final keep =
        await store.readBookValue(book, '$_keepPrefix${book.id}') == true;
    scope.check();
    return (
      storedBytes: stored,
      limitBytes: capacity,
      bookBytes: bytes,
      keepOffline: keep,
    );
  }

  Future<int> _bytes(String prefix) async {
    final rows = await store.db.rows(
      'SELECT coalesce(sum(length(CAST(value AS BLOB))),0) AS bytes FROM app_meta WHERE key GLOB ?',
      ['$prefix*'],
    );
    return rows.single['bytes'] as int;
  }

  Future<({String prefix, void Function() check})> _capture(
    Book book,
    void Function() check,
  ) async {
    check();
    final vault = store.vault;
    await vault.ensureLoaded();
    final private = vault.isPrivate(book.id);
    final session = private ? vault.captureSession() : null;
    void require() {
      check();
      if (vault.isPrivate(book.id) != private) throw const RequestCancelled();
      if (session != null) vault.checkSession(session);
    }

    require();
    return (prefix: private ? BookVault.dataPrefix : '', check: require);
  }

  Future<void> keepOffline(Book book, bool keep, void Function() check) async {
    final scope = await _capture(book, check);
    await store.db.atomic(
      () async {
        scope.check();
        await store.writeBookValue(
          book,
          '$_keepPrefix${book.id}',
          keep ? true : null,
        );
        store.db.beforeCommit(scope.check);
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }

  Future<void> clearBook(Book book, void Function() check) async {
    final scope = await _capture(book, check);
    await store.db.atomic(
      () async {
        scope.check();
        final key = '$_prefix${book.id}:';
        if (scope.prefix.isEmpty) {
          await store.db.write('DELETE FROM app_meta WHERE key GLOB ?', [
            '$key*',
          ]);
        } else {
          await store.vault.deletePrefix(key);
        }
        store.db.beforeCommit(scope.check);
        store.db.afterCommit(
          () =>
              _cleared.update(book.id, (value) => value + 1, ifAbsent: () => 1),
        );
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }

  Future<ReaderSpeechClip?> readClip(
    Book book,
    String identity,
    void Function() check,
  ) async {
    check();
    final scope = await _capture(book, check);
    if (scope.prefix.isNotEmpty) throw const RequestCancelled();
    final revision = _cleared[book.id];
    final clip = _decode(
      await store.readBookValue(book, _clipKey(book, identity)),
    );
    scope.check();
    if (revision != _cleared[book.id]) throw const RequestCancelled();
    return clip;
  }

  Future<ReaderSpeechClip> obtain({
    required Book book,
    required String identity,
    required CancellationToken token,
    required void Function() check,
    required Future<ReaderSpeechClip> Function() synthesize,
    Future<void> Function()? validate,
    void Function(ReaderSpeechClip)? onGenerated,
  }) async {
    await store.vault.ensureLoaded();
    final private = store.vault.isPrivate(book.id);
    final revision = _cleared[book.id];
    void allowed() {
      token.check();
      check();
      if (private ||
          store.vault.isPrivate(book.id) ||
          revision != _cleared[book.id]) {
        throw const RequestCancelled();
      }
    }

    allowed();
    await validate?.call();
    final key = _clipKey(book, identity);
    final known = await readClip(book, identity, allowed);
    allowed();
    if (known != null) {
      final capacity = await _limit();
      allowed();
      if (capacity > 0) await _touch(key, allowed, validate);
      await validate?.call();
      allowed();
      return known;
    }

    if (_pending[key] case final active?) {
      final clip = await active;
      await validate?.call();
      allowed();
      return clip;
    }
    Future<ReaderSpeechClip> generate() async {
      allowed();
      final clip = await synthesize();
      final capacity = await _limit();
      await validate?.call();
      allowed();
      if (capacity > 0) {
        await _cache(book, key, clip, capacity, allowed, validate);
      }
      allowed();
      onGenerated?.call(clip);
      return clip;
    }

    final pending = _pending[key] = generate();
    try {
      return await pending;
    } finally {
      _pending.remove(key);
    }
  }

  static String _clipKey(Book book, String identity) =>
      '$_prefix${book.id}:$identity';

  Future<void> _touch(
    String key,
    void Function() check,
    Future<void> Function()? validate,
  ) => store.db.atomic(
    () async {
      await validate?.call();
      check();
      await store.db.write(
        "UPDATE app_meta SET value=json_set(value,'\$.saved',?) WHERE key=? AND json_valid(value)",
        [DateTime.now().microsecondsSinceEpoch, key],
      );
      store.db.beforeCommit(check);
    },
    tables: {'app_meta'},
    metadataDomains: {MetadataDomain.books},
  );

  ReaderSpeechClip? _decode(Object? raw) {
    if (raw case {
      'audio': final String audio,
      'sha256': final String digest,
    } when audio.length <= ((ReaderSpeechClip.maxBytes + 2) ~/ 3) * 4) {
      try {
        final bytes = base64Decode(audio);
        if (sha256.convert(bytes).toString() != digest) return null;
        return ReaderSpeechClip.fromWave(bytes);
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  Future<void> _cache(
    Book book,
    String key,
    ReaderSpeechClip clip,
    int capacity,
    void Function() check,
    Future<void> Function()? validate,
  ) async {
    final record = {
      'saved': DateTime.now().microsecondsSinceEpoch,
      'sha256': sha256.convert(clip.bytes).toString(),
      'audio': base64Encode(clip.bytes),
    };
    var remaining = capacity - jsonEncode(record).length;
    if (remaining < 0) return;
    await store.db.atomic(
      () async {
        await validate?.call();
        check();
        final clips = await store.db.rows(
          'SELECT key,length(value) AS bytes FROM app_meta WHERE key GLOB ? AND key<>? '
          "ORDER BY CASE WHEN json_valid(value) THEN json_extract(value,'\$.saved') END DESC,key",
          ['$_prefix*', key],
        );
        final protected = await store.db.rows(
          'SELECT key FROM app_meta WHERE key GLOB ? AND value=?',
          ['$_keepPrefix*', 'true'],
        );
        final booksToKeep = protected
            .map((row) => (row['key'] as String).substring(_keepPrefix.length))
            .toSet();
        bool kept(Map<String, Object?> row) {
          final owner = (row['key'] as String).split(':').elementAtOrNull(1);
          return booksToKeep.contains(owner);
        }

        for (final item in clips.where(kept)) {
          remaining -= item['bytes'] as int? ?? 0;
        }
        if (remaining < 0) return;
        for (final item in clips) {
          check();
          if (kept(item)) continue;
          final bytes = item['bytes'] as int? ?? 0;
          if (bytes <= remaining) {
            remaining -= bytes;
          } else {
            await store.db.write('DELETE FROM app_meta WHERE key=?', [
              item['key'],
            ]);
          }
        }
        await store.writeBookValue(book, key, record);
        store.db.beforeCommit(check);
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }
}

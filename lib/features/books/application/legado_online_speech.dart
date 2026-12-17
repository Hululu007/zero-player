import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffmpeg_kit_flutter_new_min/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new_min/ffmpeg_session.dart';
import 'package:ffmpeg_kit_flutter_new_min/return_code.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_client.dart';
import '../../supervision/application/external_sharing_policy.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../data/books_repository.dart';
import '../data/legado/legado_speech_engine.dart';
import '../domain/book.dart';
import '../domain/legado_packages.dart';
import 'reader_local_speech.dart';

class OnlineBookVoices {
  const OnlineBookVoices(this.books);
  final BooksRepository books;
  static const _key = 'books_legado_voices_v1';

  void _requireAccess() {
    books.policy.supervision.require(SensitiveOperation.channels);
    if (!books.kindAllowed(BookKind.text) ||
        books.policy.supervision.enabled ||
        books.policy.supervision.corrupted) {
      throw const ContentBlocked();
    }
  }

  bool permitted(LegadoSpeechEngine voice) =>
      books.novelServiceAllowed(voice.endpoint.host) &&
      books.policy.textAllowed(voice.name);

  Future<Map<LegadoPackage, List<LegadoSpeechEngine>>> installed() async {
    if (books.policy.supervision.enabled ||
        books.policy.supervision.corrupted) {
      return {};
    }
    final raw = await books.store.read(_key);
    if (raw is! Map) return {};
    final output = <LegadoPackage, List<LegadoSpeechEngine>>{};
    for (final file in LegadoPackage.values.where(
      (f) => f.kind == LegadoPackageKind.speech,
    )) {
      final entries = raw[file.id];
      if (entries is! List) continue;
      for (final row in entries.whereType<Map>().take(1000)) {
        try {
          final voice = LegadoSpeechEngine.parse(row);
          if (permitted(voice)) (output[file] ??= []).add(voice);
        } on FormatException {
          continue;
        } on ArgumentError {
          continue;
        }
      }
    }
    return output;
  }

  Future<void> _save(
    LegadoPackage file,
    List<LegadoSpeechEngine>? voices,
    CancellationToken token,
  ) async {
    void validate() {
      token.check();
      _requireAccess();
      if (voices != null && !voices.every(permitted)) {
        throw const ContentBlocked();
      }
    }

    await books.store.db.atomic(() async {
      validate();
      books.store.db.beforeCommit(validate);
      final raw = await books.store.read(_key);
      final updated = raw is Map
          ? Map<String, Object?>.from(raw)
          : <String, Object?>{};
      if (voices == null) {
        updated.remove(file.id);
      } else {
        updated[file.id] = voices.map((e) => e.toJson()).toList();
      }
      await books.store.write(_key, updated);
    }, tables: {'app_meta'});
  }

  Future<void> remove(LegadoPackage file) =>
      _save(file, null, CancellationToken());

  Future<LegadoVoices> load(Uri uri, CancellationToken token) =>
      books.withNovelRequest(token, (active) async {
        final file = LegadoPackage.match(uri);
        if (file == null || file.kind != LegadoPackageKind.speech) {
          throw const FormatException('请选择已收录的朗读引擎合集');
        }
        await books.ensureSourceRiskLoaded();
        void validate(Uri target) {
          _requireAccess();
          active.check();
          if (target != uri || !books.novelServiceAllowed(uri.host)) {
            throw const ContentBlocked();
          }
        }

        validate(uri);
        final response = await DocumentClient(books.client.network.http).get(
          uri,
          headers: const {'Accept-Encoding': 'gzip'},
          maxBytes: 1024 * 1024,
          cancellation: active,
          validateTarget: validate,
          mapRedirect: (_) => throw const FormatException('朗读引擎文件发生跳转'),
        );
        final parsed = await parseLegadoVoices(response.text);
        validate(response.uri);
        final voices = parsed.voices.where(permitted).toList();
        final skipped = parsed.skipped + parsed.voices.length - voices.length;
        if (voices.isEmpty) {
          throw FormatException('没有可用音色，已跳过 $skipped 条。原有引擎已保留');
        }
        await _save(file, voices, active);
        return (voices: voices, skipped: skipped);
      });
}

/// One foreground selection. Use the same revocable, per-origin speech
/// consent as other cloud services. No synthesized audio enters the cache.
class OnlineSpeechSession {
  OnlineSpeechSession(
    this.books,
    this.book,
    this.chapter,
    this.voice,
    this.sharing,
    this.current,
  ) : revision = sharing.revision;
  final BooksRepository books;
  final Book book;
  final BookChapter chapter;
  final LegadoSpeechEngine voice;
  final ExternalSharingPolicy sharing;
  final (int, int) revision;
  final bool Function() current;

  static ExternalSharingTarget target(LegadoSpeechEngine voice) =>
      ExternalSharingTarget(
        endpoint: voice.endpoint,
        serviceId: 'legado-http-tts',
        purpose: ExternalSharingPurpose.speech,
      );

  bool allowed() =>
      current() &&
      revision == sharing.revision &&
      OnlineBookVoices(books).permitted(voice) &&
      sharing.evaluate(
            target(voice),
            readable: books.bookAllowed(book),
            privateBook: books.store.vault.isPrivate(book.id),
            vaultUnlocked: false,
          ) ==
          ExternalSharingDecision.allowed;

  Future<ReaderSpeechClip> synthesize(
    String sentence,
    CancellationToken token,
  ) => books.withNovelRequest(token, (active) async {
    final request = voice.request(sentence);
    void check() {
      active.check();
      if (!allowed() || !books.policy.textAllowed(sentence)) {
        throw const ContentBlocked();
      }
      books.requireBook(book, chapter);
    }

    void changed() {
      if (!allowed()) active.cancel();
    }

    check();
    sharing.addListener(changed);
    books.policy.addListener(changed);
    books.store.vault.addListener(changed);
    books.sourceRiskChanges.addListener(changed);
    try {
      final client = DocumentClient(books.client.network.http);
      final audio = await withoutDocumentRetries(
        () => request.ssml != null
            ? client.postText(
                request.uri,
                request.ssml!,
                headers: {'Format': request.format!},
                maxBytes: 1024 * 1024,
                cancellation: active,
              )
            : request.form == null
            ? client.get(
                request.uri,
                maxBytes: 1024 * 1024,
                cancellation: active,
                networkTimeout: const Duration(seconds: 18),
                validateTarget: (target) {
                  check();
                  if (target != request.uri) throw const ContentBlocked();
                },
                mapRedirect: (_) => throw const FormatException('在线朗读不允许跳转'),
              )
            : client.postForm(
                request.uri,
                request.form!,
                maxBytes: 1024 * 1024,
                cancellation: active,
              ),
      );
      check();
      final result = await decodeOnlineSpeech(
        Uint8List.fromList(audio.bytes),
        active,
      );
      check();
      return result;
    } on RemoteFailure {
      throw const FormatException('在线朗读服务暂时不可用，请换一个音色');
    } finally {
      sharing.removeListener(changed);
      books.policy.removeListener(changed);
      books.store.vault.removeListener(changed);
      books.sourceRiskChanges.removeListener(changed);
    }
  });
}

Future<ReaderSpeechClip> decodeOnlineSpeech(
  Uint8List bytes,
  CancellationToken token,
) async {
  const invalid = FormatException('朗读服务没有返回有效的 WAV 或 MP3 音频');
  token.check();
  if (bytes.length < 12 || bytes.length > 1024 * 1024) throw invalid;
  final header = ByteData.sublistView(bytes);
  final wave =
      header.getUint32(0) == 0x52494646 && header.getUint32(8) == 0x57415645;
  final mp3 =
      header.getUint32(0) >> 8 == 0x494433 ||
      header.getUint16(0) & 0xffe0 == 0xffe0;
  if (!mp3 && !wave) throw invalid;
  if (wave) {
    try {
      return ReaderSpeechClip.fromWave(bytes);
    } on FormatException {
      // WAV files can contain extra metadata or another sample format.
    }
  }
  final directory = await Directory.systemTemp.createTemp('novel-speech-');
  try {
    final input = File('${directory.path}/input');
    final output = File('${directory.path}/clip.wav');
    await input.writeAsBytes(bytes);
    token.check();
    final done = Completer<FFmpegSession>();
    final session = await FFmpegKit.executeWithArgumentsAsync([
      '-nostdin',
      '-loglevel',
      'error',
      '-protocol_whitelist',
      'file',
      '-f',
      wave ? 'wav' : 'mp3',
      '-i',
      input.path,
      '-map',
      '0:a:0',
      '-vn',
      '-ac',
      '1',
      '-ar',
      '16000',
      '-c:a',
      'pcm_s16le',
      '-bitexact',
      '-fs',
      '${ReaderSpeechClip.maxBytes + 4096}',
      '-f',
      'wav',
      output.path,
    ], done.complete);
    final unlink = token.listen(
      () => unawaited(FFmpegKit.cancel(session.getSessionId())),
    );
    try {
      final completed = await done.future;
      token.check();
      if (!ReturnCode.isSuccess(await completed.getReturnCode()) ||
          !await output.exists() ||
          await output.length() > ReaderSpeechClip.maxBytes) {
        throw invalid;
      }
      return ReaderSpeechClip.fromWave(await output.readAsBytes());
    } finally {
      unlink();
    }
  } finally {
    await directory.delete(recursive: true);
  }
}

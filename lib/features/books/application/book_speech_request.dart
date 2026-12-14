import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/network_target_policy.dart';
import '../../settings/data/model_service_store.dart';
import 'reader_local_speech.dart';

part 'azure_speech_request.dart';
part 'openai_speech_request.dart';

typedef ModelSpeechVoice = ({String id, bool custom});

/// The reviewed payload, with no credential or connection behavior.
sealed class BookSpeechRequest {
  BookSpeechRequest._(this.protocol, this.model, this.endpoint, this.body)
    : byteLength = utf8.encode(body).length;

  factory BookSpeechRequest.forService(
    ModelService service, {
    required String text,
    required ModelSpeechVoice voice,
    required double speed,
    required String instructions,
  }) {
    final build = switch (service.protocol) {
      ModelServiceProtocol.openAiCompatible => OpenAiSpeechRequest.new,
      ModelServiceProtocol.azureSpeech => AzureSpeechRequest.new,
      _ => throw const FormatException('该协议暂不支持 AI 朗读'),
    };
    return build(
      address: service.endpoint,
      model: service.model,
      text: text,
      voice: voice,
      speed: speed,
      instructions: instructions,
    );
  }

  static const _waveHeaderBytes = 44;
  static const pcmReplyLimit = ReaderSpeechClip.maxBytes - _waveHeaderBytes;
  static const waveReplyLimit = ReaderSpeechClip.maxBytes;
  final ModelServiceProtocol protocol;
  final String model;
  final Uri endpoint;
  final String body;
  final int byteLength;
  int get characters => body.length;

  static String? versionFor(ModelServiceProtocol? protocol) =>
      switch (protocol) {
        ModelServiceProtocol.openAiCompatible => OpenAiSpeechRequest.version,
        ModelServiceProtocol.azureSpeech => AzureSpeechRequest.version,
        _ => null,
      };

  static Uri endpointFor(ModelService service) => switch (service.protocol) {
    ModelServiceProtocol.openAiCompatible => OpenAiSpeechRequest.endpointFor(
      service.endpoint,
    ),
    ModelServiceProtocol.azureSpeech => AzureSpeechRequest.endpointFor(
      service.endpoint,
    ),
    _ => throw const FormatException('该协议暂不支持 AI 朗读'),
  };

  Future<ReaderSpeechClip> readClip(
    Stream<Uint8List> stream,
    CancellationToken token,
    void Function() check,
  ) async {
    final bytes = await _readSpeechAudio(
      stream,
      token,
      check,
      this is AzureSpeechRequest ? waveReplyLimit : pcmReplyLimit,
    );
    token.check();
    check();
    return switch (this) {
      OpenAiSpeechRequest() => _speechPcmWave(bytes),
      AzureSpeechRequest() => _readAzureSpeechWave(bytes),
    };
  }
}

void _validateSpeechRequest(Uri address, String model, String text) {
  NetworkTargetPolicy.validateUri(address);
  if (address.scheme != 'https' ||
      address.hasQuery ||
      address.hasFragment ||
      model.trim().isEmpty ||
      text.trim().isEmpty ||
      text.length > 4096) {
    throw const FormatException('语音请求的地址、模型或正文无效');
  }
}

Future<Uint8List> _readSpeechAudio(
  Stream<Uint8List> stream,
  CancellationToken token,
  void Function() check,
  int maxBytes,
) async {
  token.check();
  check();
  final audio = BytesBuilder();
  final done = Completer<void>();
  void fail(Object error) {
    if (!done.isCompleted) done.completeError(error);
  }

  final subscription = stream.listen(
    (bytes) {
      if (done.isCompleted) return;
      try {
        token.check();
        check();
        if (audio.length + bytes.length > maxBytes) {
          throw const FormatException('单段语音超过大小限制，请缩小选区或提高合成语速');
        }
        audio.add(bytes);
      } catch (error) {
        fail(error);
      }
    },
    onError: (Object _) => fail(const FormatException('语音数据接收中断，请重新预览后重试')),
    onDone: () {
      if (!done.isCompleted) done.complete();
    },
  );
  final unlink = token.listen(() => fail(const RequestCancelled()));
  try {
    await done.future.timeout(
      const Duration(seconds: 35),
      onTimeout: () => throw const FormatException('等待语音数据超时，请重新预览后重试'),
    );
    token.check();
    check();
    return audio.takeBytes();
  } finally {
    unlink();
    await subscription.cancel();
  }
}

ReaderSpeechClip _speechPcmWave(Uint8List pcm) {
  if (pcm.isEmpty || pcm.length.isOdd) {
    throw const FormatException('语音服务返回的 PCM 样本不完整');
  }
  const sampleRate = 24000;
  const headerBytes = BookSpeechRequest._waveHeaderBytes;
  final wave = Uint8List(headerBytes + pcm.length);
  wave.setRange(headerBytes, wave.length, pcm);
  ByteData.sublistView(wave)
    ..setUint32(0, 0x52494646)
    ..setUint32(4, wave.length - 8, Endian.little)
    ..setUint32(8, 0x57415645)
    ..setUint32(12, 0x666d7420)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, sampleRate, Endian.little)
    ..setUint32(28, sampleRate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(36, 0x64617461)
    ..setUint32(40, pcm.length, Endian.little);
  return ReaderSpeechClip.fromWave(wave);
}

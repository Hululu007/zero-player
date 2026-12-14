part of 'book_speech_request.dart';

final class OpenAiSpeechRequest extends BookSpeechRequest {
  factory OpenAiSpeechRequest({
    required Uri address,
    required String model,
    required String text,
    required ModelSpeechVoice voice,
    required double speed,
    required String instructions,
  }) {
    _validateSpeechRequest(address, model, text);
    if (!_voiceId.hasMatch(voice.id) ||
        !speed.isFinite ||
        speed < .25 ||
        speed > 4 ||
        instructions.length > 4096) {
      throw const FormatException('语音请求的音色、语速或指令无效');
    }
    final style = instructions.trim();
    if (style.isNotEmpty && (model == 'tts-1' || model == 'tts-1-hd')) {
      throw const FormatException('当前模型无法使用朗读指令，请清空后重试');
    }
    return OpenAiSpeechRequest._(
      model,
      endpointFor(address),
      jsonEncode({
        'model': model,
        'input': text,
        'voice': voice.custom ? {'id': voice.id} : voice.id,
        'speed': speed,
        'response_format': 'pcm',
        'stream_format': 'audio',
        if (style.isNotEmpty) 'instructions': style,
      }),
    );
  }

  OpenAiSpeechRequest._(String model, Uri endpoint, String body)
    : super._(ModelServiceProtocol.openAiCompatible, model, endpoint, body);

  static const version = 'openai-speech-pcm-24k-v1';
  static final _voiceId = RegExp(r'^[A-Za-z0-9._-]{1,128}$');

  static Uri endpointFor(Uri address) {
    final segments = address.pathSegments.toList();
    while (segments.isNotEmpty && segments.last.isEmpty) {
      segments.removeLast();
    }
    if (segments.length >= 2 &&
        segments[segments.length - 2] == 'audio' &&
        segments.last == 'speech') {
      return address;
    }
    return address.replace(pathSegments: [...segments, 'audio', 'speech']);
  }
}

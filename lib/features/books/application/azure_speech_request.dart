part of 'book_speech_request.dart';

final class AzureSpeechRequest extends BookSpeechRequest {
  factory AzureSpeechRequest({
    required Uri address,
    required String model,
    required String text,
    required ModelSpeechVoice voice,
    required double speed,
    required String instructions,
  }) {
    _validateSpeechRequest(address, model, text);
    final voiceName = _standardVoice.firstMatch(voice.id);
    if (voice.custom || voiceName == null || voiceName.end != voice.id.length) {
      throw const FormatException('请填写包含语言和地区的 Azure Speech 标准音色 ID');
    }
    if (!speed.isFinite || speed < .5 || speed > 2) {
      throw const FormatException('请输入 0.5 到 2 之间的合成语速');
    }
    if (instructions.trim().isNotEmpty || !text.runes.every(_xmlCharacter)) {
      throw const FormatException('Azure Speech 请求需要有效的朗读正文');
    }
    final locale = voiceName.group(1)!;
    final escaped = const HtmlEscape(HtmlEscapeMode.element).convert(text);
    final content = speed == 1
        ? escaped
        : '<prosody rate="$speed">$escaped</prosody>';
    final body =
        '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="$locale">'
        '<voice name="${voice.id}">$content</voice></speak>';
    return AzureSpeechRequest._(model, endpointFor(address), body);
  }

  AzureSpeechRequest._(String model, Uri endpoint, String body)
    : super._(ModelServiceProtocol.azureSpeech, model, endpoint, body);

  static const version = 'azure-speech-ssml-wave-24k-v1';
  static const outputFormat = 'riff-24khz-16bit-mono-pcm';
  static final _standardVoice = RegExp(
    r'^([a-z]{2,3}(?:-[A-Z][a-z]{3})?-(?:[A-Z]{2}|[0-9]{3}))-[A-Za-z][A-Za-z0-9._:-]{0,100}$',
  );

  static Uri endpointFor(Uri address) =>
      address.path.isEmpty || address.path == '/'
      ? address.replace(path: '/cognitiveservices/v1')
      : address;

  static bool _xmlCharacter(int code) =>
      code == 9 ||
      code == 10 ||
      code == 13 ||
      code >= 0x20 && code <= 0xd7ff ||
      code >= 0xe000 && code <= 0xfffd ||
      code >= 0x10000 && code <= 0x10ffff;
}

ReaderSpeechClip _readAzureSpeechWave(Uint8List bytes) {
  const invalid = FormatException('Azure Speech 返回的 24 kHz 单声道 PCM 音频无效');
  if (bytes.length <= BookSpeechRequest._waveHeaderBytes) throw invalid;
  final wave = ByteData.sublistView(bytes);
  if (wave.getUint32(0) != 0x52494646 || // RIFF
      wave.getUint32(4, Endian.little) != bytes.length - 8 ||
      wave.getUint32(8) != 0x57415645) {
    // WAVE
    throw invalid;
  }
  var hasFormat = false;
  Uint8List? samples;
  for (var offset = 12; offset < bytes.length;) {
    if (bytes.length - offset < 8) throw invalid;
    final kind = wave.getUint32(offset);
    final size = wave.getUint32(offset + 4, Endian.little);
    final start = offset + 8;
    final end = start + size;
    offset = end + (size.isOdd ? 1 : 0);
    if (offset > bytes.length) throw invalid;
    switch (kind) {
      case 0x666d7420: // fmt
        if (hasFormat || !_hasAzurePcmFormat(wave, start, size)) throw invalid;
        hasFormat = true;
      case 0x64617461: // data
        if (!hasFormat || samples != null || size == 0 || size.isOdd) {
          throw invalid;
        }
        samples = Uint8List.sublistView(bytes, start, end);
    }
  }
  if (samples == null) throw invalid;
  return _speechPcmWave(samples);
}

bool _hasAzurePcmFormat(ByteData wave, int start, int size) =>
    (size == 16 ||
        size == 18 && wave.getUint16(start + 16, Endian.little) == 0) &&
    wave.getUint16(start, Endian.little) == 1 &&
    wave.getUint16(start + 2, Endian.little) == 1 &&
    wave.getUint32(start + 4, Endian.little) == 24000 &&
    wave.getUint32(start + 8, Endian.little) == 48000 &&
    wave.getUint16(start + 12, Endian.little) == 2 &&
    wave.getUint16(start + 14, Endian.little) == 16;

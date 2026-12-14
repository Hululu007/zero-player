import 'dart:math' as math;
import 'dart:typed_data';

import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/reader_local_speech.dart';

final class FakeBookSpeechProvider implements LocalBookSpeechProvider {
  FakeBookSpeechProvider({this.render});

  final Future<Uint8List> Function(String, CancellationToken)? render;
  final calls = <String>[];

  @override
  String get id => 'fixture-voice';

  @override
  LocalBookVoice get voice => (id: 'tone', label: '本机音频夹具');

  @override
  Future<Uint8List> synthesize(String sentence, CancellationToken token) async {
    token.check();
    calls.add(sentence);
    return await render?.call(sentence, token) ?? sampleSpeechWave();
  }
}

Uint8List sampleSpeechPcm({int milliseconds = 700}) => Uint8List.sublistView(
  sampleSpeechWave(milliseconds: milliseconds, rate: 24000),
  44,
);

Uint8List sampleSpeechWave({int milliseconds = 700, int rate = 16000}) {
  final samples = rate * milliseconds ~/ 1000;
  final bytes = Uint8List(44 + samples * 2);
  final header = ByteData.sublistView(bytes)
    ..setUint32(0, 0x52494646)
    ..setUint32(4, bytes.length - 8, Endian.little)
    ..setUint32(8, 0x57415645)
    ..setUint32(12, 0x666d7420)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, rate, Endian.little)
    ..setUint32(28, rate * 2, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(36, 0x64617461)
    ..setUint32(40, samples * 2, Endian.little);
  for (var index = 0; index < samples; index++) {
    final sample = (5000 * math.sin(index * 440 * 2 * math.pi / rate)).round();
    header.setInt16(44 + index * 2, sample, Endian.little);
  }
  return bytes;
}

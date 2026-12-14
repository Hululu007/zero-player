import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_speech_request.dart';

import '../../test_support/local_voice_fixture.dart';

final _region = Uri.https('speech-fixture.example', '/');
const _voice = (id: 'zh-CN-XiaoxiaoNeural', custom: false);
const _spoken = '船名 A&B <北风> 🙂';

void main() {
  test('Azure Speech reviews a regional path and escapes text into SSML', () {
    final request = _request(speed: 1.25);
    expect(request.endpoint, Uri.https(_region.host, '/cognitiveservices/v1'));
    expect(
      request.body,
      '<speak version="1.0" xmlns="http://www.w3.org/2001/10/synthesis" xml:lang="zh-CN">'
      '<voice name="zh-CN-XiaoxiaoNeural">'
      '<prosody rate="1.25">船名 A&amp;B &lt;北风&gt; 🙂</prosody></voice></speak>',
    );
    expect(request.byteLength, utf8.encode(request.body).length);
    final proxy = Uri.https('speech-fixture.example:8443', '/proxy/voice');
    final neutral = _request(
      address: proxy,
      voice: (id: 'sr-Latn-RS-NicholasNeural', custom: false),
    );
    expect(neutral.endpoint, proxy);
    expect(neutral.body, contains('xml:lang="sr-Latn-RS"'));
    expect(neutral.body, isNot(contains('<prosody')));
  });

  test('invalid Azure voice settings cannot produce an SSML request', () {
    for (final build in [
      () => _request(address: _region.replace(scheme: 'http')),
      () => _request(address: _region.replace(query: 'key=fixture')),
      () => _request(voice: (id: 'alloy', custom: false)),
      () => _request(voice: (id: _voice.id, custom: true)),
      () => _request(voice: (id: 'zh-CN-Name" token="fixture', custom: false)),
      () => _request(text: '书名\u0001'),
      () => _request(speed: 2.25),
      () => _request(speed: .25),
      () => _request(instructions: '头一行朗读指令'),
    ]) {
      expect(build, throwsFormatException);
    }
  });

  test('bounded wave reply is normalized from split chunks', () async {
    final expected = sampleSpeechWave(rate: 24000);
    final bytes = Uint8List(expected.length + 12)
      ..setRange(0, 36, expected)
      ..setRange(48, expected.length + 12, expected, 36);
    ByteData.sublistView(bytes)
      ..setUint32(4, bytes.length - 8, Endian.little)
      ..setUint32(36, 0x4a554e4b) // JUNK
      ..setUint32(40, 3, Endian.little);
    final clip = await _request().readClip(
      Stream.fromIterable([
        Uint8List.sublistView(bytes, 0, 13),
        Uint8List.sublistView(bytes, 13, 49),
        Uint8List.sublistView(bytes, 49),
      ]),
      CancellationToken(),
      () {},
    );
    expect(clip.bytes, expected);
    expect(clip.duration, const Duration(milliseconds: 700));
  });

  test(
    'partial, oversized and different sample formats cannot be played',
    () async {
      final request = _request();
      final complete = sampleSpeechWave(rate: 24000);
      final wrongChunk = Uint8List.fromList(complete);
      ByteData.sublistView(
        wrongChunk,
      ).setUint32(40, wrongChunk.length, Endian.little);
      for (final bytes in [
        Uint8List(1),
        sampleSpeechWave(),
        Uint8List.sublistView(complete, 0, complete.length - 1),
        wrongChunk,
        Uint8List(BookSpeechRequest.waveReplyLimit + 1),
      ]) {
        await expectLater(
          request.readClip(Stream.value(bytes), CancellationToken(), () {}),
          throwsFormatException,
        );
      }
    },
  );
}

AzureSpeechRequest _request({
  Uri? address,
  ModelSpeechVoice voice = _voice,
  String text = _spoken,
  double speed = 1,
  String instructions = '',
}) => AzureSpeechRequest(
  address: address ?? _region,
  model: _voice.id,
  text: text,
  voice: voice,
  speed: speed,
  instructions: instructions,
);

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_script_codec.dart';
import 'package:zero_player/features/books/domain/book.dart';

const _fixture = '星河入梦 🌙';
const _key = '0123456789abcdef';
const _iv = 'abcdef9876543210';

void main() {
  test(
    'Java value imports have their own permission revision and bounded buffers',
    () {
      final source = parseBookSourceRecord({
        'bookSourceName': '旧版格式',
        'bookSourceUrl': 'https://novels.example',
        'searchUrl': '/q',
        'ruleContent': {
          'content': '@js:var imp=new JavaImporter(Packages.java.lang);result',
        },
      });
      expect(bookScriptApprovalKey(source), startsWith('java-values-v1:'));
      expect(source.needsScriptReview, isTrue);
      final codec = LegadoScriptCodec(approved: true);
      final data = utf8.encode('春秋');
      final encoded = gzip.encode(data);
      expect(codec('gunzip', [encoded]), data.map((b) => b.toSigned(8)));
      expect(codec('gunzip', [gzip.encode(List.filled(65536, 0))]), isNull);
      expect(
        codec('binary64', [
          [255, 255],
          2,
        ]),
        '//8=',
      );
      expect(
        codec('binary64', [
          [-1, -1],
          11,
        ]),
        '__8',
      );
      expect(
        codec('binary64', [List.filled(58, 1), 4]),
        matches(RegExp(r'^[A-Za-z0-9]{76}\r\nAQ==\r\n$')),
      );
    },
  );

  test('source review covers both object and legacy data operations', () {
    for (final method in [
      'createSymmetricCrypto',
      'aesBase64DecodeToString',
      'desEncodeToBase64String',
      'tripleDESDecodeStr',
      'HMacHex',
      'HMacBase64',
    ]) {
      final source = parseBookSourceRecord({
        'bookSourceName': '规则数据格式',
        'bookSourceUrl': 'https://novels.example',
        'searchUrl': '/query?q={{key}}',
        'ruleContent': {'content': 'p@text@js:java.$method(result)'},
      });
      expect(source.needsScriptReview, isTrue, reason: method);
      expect(source.legado!.cautions.join(), contains('本地转换'));
      expect(bookScriptApprovalKey(source), startsWith('codec-v1:'));
      expect(
        bookScriptApprovalKey(BookSource.fromJson(source.toJson())),
        bookScriptApprovalKey(source),
      );
    }
    final codec = LegadoScriptCodec();
    for (final op in ['cipher', 'hmac']) {
      expect(() => codec(op, []), throwsFormatException);
    }
  });

  test('matches Java Cipher output for UTF-8, hex and signed byte arrays', () {
    // Generated independently with JDK 21 Cipher and IvParameterSpec.
    const cases = {
      'AES/CBC/PKCS5Padding': '/Fc7FmusKh5a+SHXVRUYFxLd9LOS+03K74MMqva3KLM=',
      'AES/CBC/NoPadding': 'PjwA4xyya4QradSx8tT/wQ==',
      'AES/ECB/PKCS5Padding': 'VuneznB1ro4cWVRIbWQFDacl5DRL7WZ05cj8qcPFlkw=',
      'DES/CBC/PKCS5Padding': '8CL33JKEEcHDrnYotmAUP8rS5LiMno+K',
      'DES/ECB/PKCS5Padding': 'InEXTppq2mL3xW25uHcosashif2iURzL',
      'DESede/CBC/PKCS5Padding': 'KoP0GpHmoucWiTY6VbCNPD9DunVnRa8U',
      'DESede/ECB/PKCS5Padding': '4TjOwJYqNgwNTboSMhQjFIGFyRzfloCJ',
    };
    final codec = LegadoScriptCodec(approved: true);
    for (final MapEntry(key: spec, value: encoded) in cases.entries) {
      final aes = spec.startsWith('AES');
      final key = aes
          ? _key
          : spec.startsWith('DESede')
          ? '${_key}ABCDEFGH'
          : _key.substring(0, 8);
      final iv = spec.contains('/ECB/')
          ? ''
          : aes
          ? _iv
          : _iv.substring(0, 8);
      final text = spec.endsWith('/NoPadding') ? '1234567890abcdef' : _fixture;
      final signed = base64.decode(encoded).map((b) => b.toSigned(8)).toList();
      final hex = base64
          .decode(encoded)
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
      Object? run(String op, Object value) =>
          codec('cipher', [spec, key, iv, op, value, 'utf8']);
      expect(run('encryptBase64', text), encoded, reason: spec);
      expect(run('encrypt', utf8.encode(text)), signed, reason: spec);
      expect(run('encryptHex', text), hex, reason: spec);
      for (final value in [hex, encoded, signed]) {
        expect(run('decryptStr', value), text, reason: spec);
      }
    }
  });

  test('padding, explicit charsets, optional failures and data limits', () {
    final codec = LegadoScriptCodec(approved: true);
    Object? run(
      Object input, {
      String mode = 'aes/cbc/pkcs7padding',
      Object key = _key,
      Object iv = _iv,
      String op = 'decryptStr',
      String charset = 'utf-8',
    }) => codec('cipher', [mode, key, iv, op, input, charset]);
    expect(run('0nL4aJmSvS1TPZRHDPXxRw==', charset: 'gbk'), '第三章');
    expect(run('PqT6TuLOnMLUZCaPHLe5bg=='), '');
    expect(run('', op: 'encryptBase64'), 'PqT6TuLOnMLUZCaPHLe5bg==');
    expect(
      run(
        'iTywQ5F3WmUG0OIKGTS2iw==',
        key: utf8.encode(_key),
        iv: utf8.encode(_iv),
      ),
      '春秋',
    );
    for (final data in [
      'bad',
      '###',
      'AAAAAAAAAAAAAAAAAAAAAA==',
      [256],
      [-129],
      List.filled(65536, 1),
    ]) {
      expect(run(data), isNull);
    }
    expect(run('abc', op: 'encrypt', mode: 'AES/CBC/NoPadding'), isNull);
    expect(run('xx', op: 'encrypt', iv: ''), isNull);
    expect(run('xx', op: 'encrypt', key: 'short'), isNull);
    expect(run('xx', op: 'encrypt', mode: 'unknown'), isNull);
  });

  test('digest and HMAC byte order match Java MessageDigest and Mac', () {
    const cases = {
      'MD5': 'Vd7vGx8oZrj+4X82tLkh1A==',
      'HmacMD5': 'A6c4cJlVe8PFTg1ukcN7sQ==',
      'SHA-1': 'irr2CUyY9XjTx7xgNAWIrjfRHMk=',
      'HmacSHA1': 'lH6vATmLBiZ7vTOlW8s/fTGJAek=',
      'SHA-224': 'GDQBQNkY5lgCO7V+YW+tXTNnbzDK7qyOhIGLUQ==',
      'HmacSHA224': 'e/Ltb/TcZlLU5FCJ15N4dbkXGN6SLIgyh/j/+w==',
      'SHA-256': 'HmMFx3MbZyhiBQzItndOdFrBsBi+EQKWqJHd+IAT0PM=',
      'HmacSHA256': 'qMNgncxBzxjTms4xCbBKYy2opPAsAW0PNQ9hON9QWDI=',
      'SHA-384':
          'o6XPKyMbLB+T3gCjWNnCdL4klnaI1CcSlLuhowOqeerVOZwyy4O6eFQ0PTqEB5ET',
      'HmacSHA384':
          'u9eZZRZYMwgvEp39yJD949cQlq2PJqul7+yO/ouOcTVG+pzcf/gSDCYz0q4uE17t',
      'SHA-512':
          '/Wb/EB5ohiJanaie+xoe6hOENZeRfwgzY7Yl2NQaFEykvf0CcOin8Y5Ma+Us9MqS17BS/TzXxYoWhc2hd4Xlxw==',
      'HmacSHA512':
          '1RNZMFi3w93dUgYZsSh2eVcVyqprVmgc1mzRG4wBaSZ3cQbJYYRaV4swlX7Er0KnbmTfphUGl9viswUpP/s4Jg==',
    };
    final codec = LegadoScriptCodec(approved: true);
    for (final MapEntry(key: algorithm, value: encoded) in cases.entries) {
      final op = algorithm.startsWith('Hmac') ? 'hmac' : 'digest';
      Object? run(String format) =>
          codec(op, [algorithm, _fixture, 'fixture', format]);
      expect(run('base64'), encoded, reason: algorithm);
      expect(
        run('hex'),
        base64
            .decode(encoded)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join(),
      );
    }
  });

  test('UUIDs are fresh per job and stable across the same job replay', () {
    final codec = LegadoScriptCodec();
    final id = codec('uuid', []) as String;
    expect(
      id,
      matches(
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
        ),
      ),
    );
    final second = codec('uuid', []);
    expect(second, isNot(id));
    final replay = LegadoScriptCodec(ids: List.of(codec.ids));
    expect(replay('uuid', []), id);
    expect(replay('uuid', []), second);
    expect(replay('uuid', []), isNot(second));
    expect(LegadoScriptCodec()('uuid', []), isNot(id));
  });
}

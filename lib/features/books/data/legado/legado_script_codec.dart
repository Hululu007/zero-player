import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/api.dart';
import 'package:pointycastle/block/aes.dart';
import 'package:pointycastle/block/desede_engine.dart';
import 'package:pointycastle/block/modes/cbc.dart';
import 'package:pointycastle/paddings/pkcs7.dart';

import 'legado_script_text.dart';

/// Local transformations for source-provided data. No platform keystore,
/// persistent key cache, account state or network is available here.
final class LegadoScriptCodec {
  LegadoScriptCodec({this.approved = false, List<String>? ids})
    : ids = ids ?? [];

  final bool approved;
  final List<String> ids;
  int _index = 0;
  late final _random = Random.secure();

  // On a worker restart after java.ajax, replay the same UUID sequence.
  // Otherwise the rule could generate a different URL on every attempt.
  String _uuid() {
    if (_index >= 4096) throw const FormatException('书源随机标识数量超过限制');
    if (_index == ids.length) {
      final bytes = List.generate(16, (_) => _random.nextInt(256));
      bytes[6] = (bytes[6] & 15) | 64;
      bytes[8] = (bytes[8] & 63) | 128;
      final hex = _hex(bytes);
      ids.add(
        '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}',
      );
    }
    return ids[_index++];
  }

  Object? call(String operation, Object? args) {
    if (operation == 'uuid') return _uuid();
    if (operation != 'digest' && !approved) {
      throw const FormatException('请先在书源管理中确认该书源使用本地数据转换');
    }
    if (args is! List || args.length > 6) {
      throw const FormatException('书源转换参数无效');
    }
    // Keep malformed *data* catchable by existing JS fallback rules.
    // Permission, call count and transfer budgets are checked outside.
    try {
      return switch (operation) {
        'digest' || 'hmac' => _digest(operation, args),
        'cipher' => _cipher(args),
        'binary64' => _base64(args),
        'gunzip' when args.length == 1 => _unGzip(legadoByteList(args.first)),
        _ => null,
      };
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    }
  }
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

Object? _digest(String operation, List args) {
  if (args case [String name, final data, final key, String format]) {
    var algorithm = name.toLowerCase().replaceAll('-', '');
    if (operation == 'hmac') {
      algorithm = algorithm.replaceFirst(RegExp('^hmac'), '');
    }
    final hash = switch (algorithm) {
      'md5' => md5,
      'sha' || 'sha1' => sha1,
      'sha224' => sha224,
      'sha256' => sha256,
      'sha384' => sha384,
      'sha512' => sha512,
      _ => null,
    };
    if (hash == null || name.length > 32) return null;
    final keyBytes = _bytes(key);
    if (keyBytes.length > 4096) return null;
    final bytes = _bytes(data);
    final result = operation == 'digest'
        ? hash.convert(bytes)
        : Hmac(hash, keyBytes).convert(bytes);
    if (format == 'bytes') return legadoSignedBytes(result.bytes);
    return format == 'base64' ? base64.encode(result.bytes) : result.toString();
  }
  return null;
}

Uint8List _bytes(Object? value, {bool encoded = false}) {
  if (value is String) {
    if (!encoded) return utf8.encode(value);
    // Hutool's byte-string decoder recognises even-length hex, otherwise
    // base64. A Java byte[] argument is already binary.
    final compact = value.replaceAll(RegExp(r'\s+'), '');
    if (compact.length.isEven && RegExp(r'^[a-fA-F0-9]+$').hasMatch(compact)) {
      return Uint8List.fromList(legadoHexBytes(compact));
    }
    return base64.decode(compact);
  }
  return Uint8List.fromList(legadoByteList(value));
}

const _encrypt = {'encrypt', 'encryptBase64', 'encryptHex', 'encryptText'};
const _decrypt = {'decrypt', 'decryptStr'};

Object? _cipher(List args) {
  if (args case [
    String transformation,
    final keyArg,
    final ivArg,
    String action,
    final data,
    String charset,
  ]) {
    if (!_encrypt.contains(action) && !_decrypt.contains(action)) return null;
    final encrypt = _encrypt.contains(action);
    if (transformation.length > 80) return null;
    final spec = transformation.toUpperCase().split('/');
    if (spec.length == 1) spec.addAll(['ECB', 'PKCS5PADDING']);
    if (spec.length != 3) return null;
    if (keyArg is String && keyArg.length > 64 ||
        ivArg is String && ivArg.length > 64) {
      return null;
    }
    var key = _bytes(keyArg);
    final iv = _bytes(ivArg ?? '');
    BlockCipher cipher;
    switch (spec.first) {
      case 'AES':
        if (!const {16, 24, 32}.contains(key.length)) return null;
        cipher = AESEngine();
      case 'DES':
        if (key.length != 8) return null;
        // EDE with three copies of the same key is single DES.
        key = Uint8List.fromList([...key, ...key, ...key]);
        cipher = DESedeEngine();
      case 'DESEDE' || 'TRIPLEDES' || '3DES':
        if (key.length != 24 && key.length != 16) return null;
        cipher = DESedeEngine();
      default:
        return null;
    }
    final block = cipher.blockSize;
    final params = KeyParameter(key);
    switch (spec[1]) {
      case 'ECB':
        if (iv.isNotEmpty) return null;
        cipher.init(encrypt, params);
      case 'CBC':
        if (iv.length != block) return null;
        cipher = CBCBlockCipher(cipher)
          ..init(encrypt, ParametersWithIV(params, iv));
      default:
        return null;
    }
    final padding = switch (spec[2]) {
      'PKCS5PADDING' || 'PKCS7PADDING' => PKCS7Padding(),
      'NOPADDING' => null,
      _ => throw const FormatException(),
    };
    var input = _bytes(data, encoded: !encrypt);
    if (encrypt && padding != null) {
      final size = input.length;
      final lastBlock = size - size % block;
      input = Uint8List(lastBlock + block)..setAll(0, input);
      padding.addPadding(Uint8List.sublistView(input, lastBlock), size % block);
    }
    if (input.length % block != 0 || input.isEmpty && padding != null) {
      return null;
    }
    final result = Uint8List(input.length);
    for (var i = 0; i < input.length; i += block) {
      cipher.processBlock(input, i, result, i);
    }
    var end = result.length;
    if (!encrypt && padding != null) {
      end -= padding.padCount(Uint8List.sublistView(result, end - block));
    }
    final bytes = Uint8List.sublistView(result, 0, end);
    return switch (action) {
      'encryptHex' => _hex(bytes),
      'encryptBase64' => base64.encode(bytes),
      'decryptStr' || 'encryptText' => legadoByteText(bytes, charset),
      _ => legadoSignedBytes(bytes),
    };
  }
  return null;
}

String? _base64(List args) {
  if (args case [final input, int flags]) {
    final bytes = legadoByteList(input);
    var output = (flags & 8 == 0 ? base64 : base64Url).encode(bytes);
    if (flags & 1 != 0) output = output.replaceAll('=', '');
    if (flags & 2 != 0) return output;
    final lines = StringBuffer();
    for (var i = 0; i < output.length; i += 76) {
      lines
        ..write(output.substring(i, min(i + 76, output.length)))
        ..write(flags & 4 == 0 ? '\n' : '\r\n');
    }
    return lines.toString();
  }
  return null;
}

List<int> _unGzip(List<int> input) {
  final sink = _BoundedBytes();
  final stream = gzip.decoder.startChunkedConversion(sink);
  try {
    for (var i = 0; i < input.length; i += 256) {
      stream.addSlice(input, i, min(i + 256, input.length), false);
    }
  } finally {
    stream.close();
  }
  return legadoSignedBytes(sink.data.takeBytes());
}

final class _BoundedBytes extends ByteConversionSinkBase {
  final data = BytesBuilder();
  @override
  void add(List<int> chunk) {
    if (data.length + chunk.length > 65535) {
      throw const FormatException('解压后的字节数组过长');
    }
    data.add(chunk);
  }

  @override
  void close() {}
}

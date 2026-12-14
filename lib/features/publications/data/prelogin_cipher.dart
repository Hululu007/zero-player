import 'dart:io';

import 'package:flutter/services.dart';

import '../../../core/platform/device_secret_cipher.dart';

final class PreloginCipher {
  const PreloginCipher();

  static const _cipher = DeviceSecretCipher(
    MethodChannel('zero_player/publication_prelogin'),
    '无法读取系统保护的预登录配置',
  );

  Future<Uint8List> transform(Uint8List bytes, {required bool seal}) async {
    if (!Platform.isWindows && !Platform.isAndroid) {
      throw const FormatException('当前平台不支持保存预登录凭据');
    }
    return _cipher.transform(bytes, seal: seal);
  }
}

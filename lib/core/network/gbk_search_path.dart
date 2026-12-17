import 'dart:async';

import 'package:enough_convert/gbk.dart';

import 'document_encoding.dart';

/// A single GBK-encoded search path verified against its rendered template.
/// The wire URI stays intact. The policy sees the same authority, query and
/// fragment, with a UTF-8 representation of just the checked path.
final class GbkSearchPath {
  GbkSearchPath(this.target, String path)
    : _decoded = target.replace(path: path) {
    if (target.scheme != 'https' ||
        target.port != 443 ||
        target.hasFragment ||
        target.userInfo.isNotEmpty ||
        target.toString().length > 2048 ||
        path.length > 2048 ||
        !RegExp(r'^/[a-zA-Z0-9_.~/ \u3400-\u9fff-]+$').hasMatch(path) ||
        path.split('/').any((part) => part == '.' || part == '..') ||
        RegExp('%5c', caseSensitive: false).hasMatch(target.path)) {
      throw const FormatException('搜索路径包含不支持的字符');
    }
    final encoded = path
        .split('/')
        .map((part) => encodeDocumentComponent(part, gbk))
        .join('/');
    if (target.replace(path: encoded) != target ||
        gbk.decode(gbk.encode(path)) != path) {
      throw const FormatException('搜索路径与已确认的 GBK 模板不符');
    }
  }

  final Uri target;
  final Uri _decoded;
  static final _key = Object();

  T run<T>(T Function() action) => runZoned(action, zoneValues: {_key: this});

  static Uri forValidation(Uri uri) {
    final active = Zone.current[_key] as GbkSearchPath?;
    return active != null && uri == active.target ? active._decoded : uri;
  }
}

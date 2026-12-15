import 'dart:io';
import '../domain/publication.dart';
import 'publication_http.dart';

final class CloudWebSession {
  CloudWebSession._(this._values, this._uc);

  bool _revoked = false;
  void revoke() => _revoked = true;

  void checkActive() {
    if (_revoked) throw const PublicationFailure(PublicationProblem.login);
  }

  final bool _uc;
  final Map<String, String> _values;
  static const _names = {'__pus', '__puus', '__uid'};
  static final _cookieValue = RegExp(r'^[\x21-\x2b\x2d-\x3a\x3c-\x7e]+$');

  factory CloudWebSession.parse(String cookie, {bool uc = false}) {
    const invalid = FormatException('请输入本人网盘网页会话的 Cookie，需包含 __pus 和 __puus');
    if (cookie.length > 8192 || cookie.contains(RegExp(r'[\r\n]'))) {
      throw invalid;
    }
    final values = <String, String>{};
    for (final part in cookie.split(';')) {
      final separator = part.indexOf('=');
      if (separator < 1) continue;
      final name = part.substring(0, separator).trim();
      if (!_names.contains(name)) continue;
      final value = part.substring(separator + 1).trim();
      if (values.containsKey(name) ||
          value.length > 4096 ||
          !_cookieValue.hasMatch(value)) {
        throw invalid;
      }
      values[name] = value;
    }
    if (!values.containsKey('__pus') || !values.containsKey('__puus')) {
      throw invalid;
    }
    return CloudWebSession._(Map.unmodifiable(values), uc);
  }

  GuestShareSession forOrigin(Uri address) {
    checkActive();
    final allowed = _uc
        ? address.host == 'pc-api.uc.cn' || address.host == 'dl-uf-zb.pds.uc.cn'
        : address.host == 'drive-pc.quark.cn' ||
              RegExp(
                r'^dl-[a-z0-9-]+\.(?:pds|drive)\.quark\.cn$',
              ).hasMatch(address.host);
    if (!allowed ||
        address.scheme != 'https' ||
        address.port != 443 ||
        address.userInfo.isNotEmpty ||
        address.hasFragment) {
      throw const PublicationFailure(PublicationProblem.unsupported);
    }
    final session = GuestShareSession(
      (uri) =>
          !_revoked && uri.origin == address.origin && uri.userInfo.isEmpty,
    );
    session.receive(address, [
      for (final entry in _values.entries)
        Cookie(entry.key, entry.value)
          ..path = '/'
          ..secure = true,
    ]);
    return session.freeze();
  }
}

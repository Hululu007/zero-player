import 'dart:io';

import '../../../../core/network/cancellation_token.dart';
import '../../../../core/network/media_http_client.dart';

/// One reviewed source revision in one repository. No file, browser,
/// application account or script can supply or read these values.
final class LegadoCookieJar {
  LegadoCookieJar(Uri site, {DateTime Function()? clock})
    : _origin = site.origin,
      _now = clock ?? DateTime.now {
    if (site.scheme != 'https' || site.userInfo.isNotEmpty) {
      throw const FormatException('临时 Cookie 仅可用于 HTTPS 书源');
    }
  }

  final String _origin;
  final DateTime Function() _now;
  final _entries = <(String, String), _Entry>{};
  int _serial = 0;
  int _revision = 0;

  void clear() {
    _entries.clear();
    _revision++;
  }

  LegadoCookieRequest request(bool Function() allowed) =>
      LegadoCookieRequest._(this, _revision, allowed);

  bool _accepts(Uri uri) =>
      uri.scheme == 'https' && uri.userInfo.isEmpty && uri.origin == _origin;

  static String _defaultPath(Uri uri) {
    final path = uri.path;
    final last = path.lastIndexOf('/');
    return last <= 0 ? '/' : path.substring(0, last);
  }

  static bool _matches(String path, String cookie) =>
      path == cookie ||
      path.startsWith(cookie) &&
          (cookie.endsWith('/') || path[cookie.length] == '/');

  void _receive(Uri target, List<String> lines) {
    if (!_accepts(target)) return;
    final now = _now();
    _entries.removeWhere((_, e) => !e.end.isAfter(now));
    for (final raw in lines.take(64)) {
      if (raw.length > 4096 || _invalid.hasMatch(raw)) continue;
      try {
        final cookie = Cookie.fromSetCookieValue(raw);
        final domain = cookie.domain?.toLowerCase().replaceFirst(
          RegExp(r'^\.'),
          '',
        );
        // Never widen scope to a parent domain or a second port.
        if (domain != null && domain != target.host) continue;
        final path = cookie.path?.startsWith('/') == true
            ? cookie.path!
            : _defaultPath(target);
        if (cookie.name.startsWith('__Host-') &&
            (domain != null || cookie.path != '/' || !cookie.secure)) {
          continue;
        }
        if (cookie.name.startsWith('__Secure-') && !cookie.secure) continue;
        final key = (cookie.name, path);
        final age = cookie.maxAge;
        final limit = now.add(const Duration(hours: 8));
        var end = cookie.expires ?? limit;
        if (age != null) {
          end = now.add(Duration(seconds: age.clamp(0, 28800)));
        }
        if (!end.isAfter(now)) {
          _entries.remove(key);
          continue;
        }
        final previous = _entries.remove(key);
        if (_entries.length >= 50) _entries.remove(_entries.keys.first);
        _entries[key] = _Entry(
          path,
          '${cookie.name}=${cookie.value}',
          end.isBefore(limit) ? end : limit,
          previous?.created ?? _serial++,
        );
      } on FormatException {
        // One invalid Set-Cookie must not hide the page or its other cookies.
      } on ArgumentError {
        continue;
      }
    }
  }

  static final _invalid = RegExp(r'[^\x20-\x7e]');

  String _header(Uri target) {
    if (!_accepts(target)) return '';
    final now = _now();
    _entries.removeWhere((_, e) => !e.end.isAfter(now));
    final path = target.path.isEmpty ? '/' : target.path;
    final selected =
        _entries.values.where((e) => _matches(path, e.path)).toList()..sort(
          (a, b) => b.path.length != a.path.length
              ? b.path.length.compareTo(a.path.length)
              : a.created.compareTo(b.created),
        );
    final values = <String>[];
    var left = 8192;
    for (final entry in selected) {
      if (entry.value.length > left) continue;
      values.add(entry.value);
      left -= entry.value.length + 2;
    }
    return values.join('; ');
  }
}

final class _Entry {
  const _Entry(this.path, this.value, this.end, this.created);
  final String path, value;
  final DateTime end;
  final int created;
}

/// Recheck at send time, after any scheduler wait. A late response from a
/// previous generation cannot restore data after a revocation or reset.
final class LegadoCookieRequest implements HttpSiteCookies {
  LegadoCookieRequest._(this.jar, this.revision, this.allowed);

  void reset() {
    if (revision == jar._revision && allowed()) jar.clear();
  }

  final LegadoCookieJar jar;
  final int revision;
  final bool Function() allowed;

  @override
  String header(Uri target) {
    if (!allowed()) throw const RequestCancelled();
    return revision == jar._revision ? jar._header(target) : '';
  }

  @override
  void receive(Uri target, List<String> values) {
    if (revision == jar._revision && allowed()) jar._receive(target, values);
  }
}

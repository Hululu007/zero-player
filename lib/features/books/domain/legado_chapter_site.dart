/// The public GET template is a permission for chapter reads only. Keep it
/// separate from ordinary book URLs, media hosts and JavaScript HTTP helpers.
final class LegadoChapterSite {
  LegadoChapterSite._(this.origin, this.path, this._request);

  final Uri origin;
  final String path;
  final RegExp _request;

  static final _prefix = RegExp(
    r'^https?://([a-z0-9.-]+)(/.*)$',
    caseSensitive: false,
  );
  static final _field = RegExp(
    r'@get:\{[\w.-]{1,64}\}|\{\{\$\.[\w.]{1,64}\}\}|\{\$\.[\w.]{1,64}\}',
    caseSensitive: false,
  );
  static final _literal = RegExp(r'^[a-zA-Z0-9_./?&=-]*$');
  static final _secret = RegExp(
    r'passw|passwd|pwd|cookie|session|credential|authorization|secret|token|login|api[_-]?key',
    caseSensitive: false,
  );

  static LegadoChapterSite? parse(String template) {
    if (template.length > 2048) return null;
    final match = _prefix.firstMatch(template);
    if (match == null) return null;
    final target = Uri.tryParse('https://${match[1]}/');
    if (target == null || target.host.isEmpty) return null;
    final path = match[2]!;
    if (path.contains('..') || path.contains('//')) return null;
    final parts = path.split('?');
    if (parts.length > 2) return null;
    if (parts.length == 2) {
      final keys = <String>{};
      for (final entry in parts.last.split('&')) {
        final pair = entry.split('=');
        if (pair.length != 2 ||
            !RegExp(r'^[\w.-]+$').hasMatch(pair.first) ||
            !keys.add(pair.first) ||
            _secret.hasMatch(pair.first)) {
          return null;
        }
      }
    }

    final expression = StringBuffer('^');
    var cursor = 0, count = 0;
    for (final item in _field.allMatches(path)) {
      final prefix = path.substring(cursor, item.start);
      if (++count > 8 ||
          !_literal.hasMatch(prefix) ||
          !(prefix.endsWith('/') || prefix.endsWith('=')) ||
          (item.end < path.length && !'/.?&'.contains(path[item.end]))) {
        return null;
      }
      expression
        ..write(RegExp.escape(prefix))
        ..write(r'[a-zA-Z0-9_-]{1,128}');
      cursor = item.end;
    }
    final suffix = path.substring(cursor);
    if (count == 0 || !_literal.hasMatch(suffix)) return null;
    expression
      ..write(RegExp.escape(suffix))
      ..write(r'$');
    return LegadoChapterSite._(
      target,
      parts.first,
      RegExp(expression.toString()),
    );
  }

  bool accepts(Uri address) {
    if (address.scheme != 'https' ||
        address.userInfo.isNotEmpty ||
        address.hasFragment ||
        address.origin != origin.origin) {
      return false;
    }
    return _request.hasMatch(
      address.hasQuery ? '${address.path}?${address.query}' : address.path,
    );
  }
}

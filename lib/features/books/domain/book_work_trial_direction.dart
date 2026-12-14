import 'dart:convert';

final class BookWorkTrialDirection {
  const BookWorkTrialDirection._(this.title, this.impact, this.direction);

  final String title, impact, direction;

  static const _titleLimit = 36;
  static const _impactLimit = 120;
  static const _directionLimit = 220;
  static const _invalid = FormatException('模型未返回两到三个有效的试写方向');
  static final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]');
  static final _spaces = RegExp(r'\s+');

  static const outputContract =
      '只返回包含两到三个不同方案的 JSON 数组。每项包含且仅包含三个字符串。'
      'title 是短标题，最多 $_titleLimit 字。impact 说明选区内最直接的情节变化，最多 $_impactLimit 字。'
      'direction 是执行该方案的写作指令，最多 $_directionLimit 字。'
      '各字段使用单行，写作范围限于所给选区。保留已核对的锁定设定。';

  static List<BookWorkTrialDirection> decode(String text) {
    if (text.length > 8192) throw _invalid;
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw _invalid;
    }
    if (decoded is! List || decoded.length < 2 || decoded.length > 3) {
      throw _invalid;
    }
    final titles = <String>{};
    final directions = <String>{};
    final options = <BookWorkTrialDirection>[];
    for (final row in decoded) {
      if (row is! Map || row.length != 3) throw _invalid;
      final title = _field(row['title'], _titleLimit);
      final impact = _field(row['impact'], _impactLimit);
      final direction = _field(row['direction'], _directionLimit);
      if (!titles.add(_identity(title)) ||
          !directions.add(_identity(direction))) {
        throw _invalid;
      }
      options.add(BookWorkTrialDirection._(title, impact, direction));
    }
    return List.unmodifiable(options);
  }

  static String _field(Object? value, int limit) {
    if (value is! String ||
        value.isEmpty ||
        value.length > limit ||
        value.trim() != value ||
        _controls.hasMatch(value) ||
        utf8.decode(utf8.encode(value)) != value) {
      throw _invalid;
    }
    return value;
  }

  static String _identity(String value) =>
      value.toLowerCase().replaceAll(_spaces, '');
}

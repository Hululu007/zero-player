import 'dart:io' show Platform;

/// Legado's timeFormat uses the local zone. timeFormatUTC takes a *raw
/// offset in milliseconds*, including offsets that are not whole hours.
String legadoDateText(String pattern, Object? arguments, {String? locale}) {
  if (pattern.length > 1024 ||
      arguments is! List ||
      arguments.length != 2 ||
      arguments.first is! num) {
    return '';
  }
  final stamp = arguments.first as num;
  final fixed = arguments.last;
  if (!stamp.isFinite ||
      stamp < -8639900000000000 ||
      stamp > 8639900000000000 ||
      fixed != null &&
          (fixed is! num ||
              !fixed.isFinite ||
              fixed < -Duration.millisecondsPerDay ||
              fixed > Duration.millisecondsPerDay)) {
    return '';
  }
  final millis = stamp.toInt();
  final offset = (fixed as num?)?.toInt();
  final date = DateTime.fromMillisecondsSinceEpoch(
    millis + (offset ?? 0),
    isUtc: offset != null,
  );
  final zh = (locale ?? Platform.localeName).toLowerCase().startsWith('zh');
  final fields = _DateFields(
    date,
    zh,
    offset != null,
    offset ?? date.timeZoneOffset.inMilliseconds,
  );
  final result = StringBuffer();
  var quoted = false;
  for (var i = 0; i < pattern.length;) {
    final c = pattern[i++];
    if (c == "'") {
      if (i < pattern.length && pattern[i] == "'") {
        i++;
        result.write("'");
      } else {
        quoted = !quoted;
      }
    } else if (quoted || !_letters.contains(c)) {
      result.write(c);
    } else {
      final start = i - 1;
      while (i < pattern.length && pattern[i] == c) {
        i++;
      }
      result.write(fields.value(c, i - start));
    }
  }
  return result.toString();
}

const _letters = 'GyYMLwWDdFEuahHkKmsSzZX';
const _months = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];
const _zhMonths = [
  '一',
  '二',
  '三',
  '四',
  '五',
  '六',
  '七',
  '八',
  '九',
  '十',
  '十一',
  '十二',
];
const _days = [
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];

class _DateFields {
  _DateFields(this.date, this.zh, this.fixed, this.offset);
  final DateTime date;
  final bool zh, fixed;
  final int offset;

  // Use UTC midnight to count calendar days across DST transitions.
  // Both calendars include January 1 in week 1. The first day of the
  // week is Monday in zh-CN and Sunday in en-US.
  late final _day = DateTime.utc(date.year, date.month, date.day);
  late final _yearStart = DateTime.utc(date.year);
  late final _nextWeekYear = _startOfWeek(DateTime.utc(date.year + 1));
  late final _next = !_day.isBefore(_nextWeekYear);
  DateTime _startOfWeek(DateTime time) =>
      time.subtract(Duration(days: (time.weekday - (zh ? 1 : 0)) % 7));
  int _week(DateTime start) =>
      _day.difference(_startOfWeek(start)).inDays ~/ 7 + 1;

  String value(String letter, int width) {
    String number(int n) => n.toString().padLeft(width, '0');
    final hour = date.hour;
    switch (letter) {
      case 'G':
        if (date.year <= 0) return zh ? '公元前' : 'BC';
        return zh ? '公元' : 'AD';
      case 'Y':
      case 'y':
        final year = date.year + (letter == 'Y' && _next ? 1 : 0);
        final display = year <= 0 ? 1 - year : year;
        return number(width == 2 ? display % 100 : display);
      case 'M':
      case 'L':
        if (width < 3) return number(date.month);
        if (zh) {
          return '${width == 3 ? date.month : _zhMonths[date.month - 1]}月';
        }
        final month = _months[date.month - 1];
        return width == 3 ? month.substring(0, 3) : month;
      case 'w':
        return number(_next ? 1 : _week(_yearStart));
      case 'W':
        return number(_week(DateTime.utc(date.year, date.month)));
      case 'D':
        return number(_day.difference(_yearStart).inDays + 1);
      case 'd':
        return number(date.day);
      case 'F':
        return number((date.day - 1) ~/ 7 + 1);
      case 'E':
        if (zh) {
          return '${width >= 4 ? "星期" : "周"}${"一二三四五六日"[date.weekday - 1]}';
        }
        final day = _days[date.weekday - 1];
        return width >= 4 ? day : day.substring(0, 3);
      case 'u':
        return number(date.weekday);
      case 'a':
        if (zh) return hour < 12 ? '上午' : '下午';
        return hour < 12 ? 'AM' : 'PM';
      case 'h':
        return number(hour % 12 == 0 ? 12 : hour % 12);
      case 'H':
        return number(hour);
      case 'k':
        return number(hour == 0 ? 24 : hour);
      case 'K':
        return number(hour % 12);
      case 'm':
        return number(date.minute);
      case 's':
        return number(date.second);
      case 'S':
        return number(date.millisecond);
      case 'z':
        if (!fixed) return date.timeZoneName;
        if (width < 4) return 'UTC';
        return zh ? '协调世界时' : 'Coordinated Universal Time';
      case 'Z':
      case 'X':
        if (letter == 'X' && offset == 0) return 'Z';
        final minutes = offset.abs() ~/ Duration.millisecondsPerMinute;
        final prefix =
            '${offset < 0 ? "-" : "+"}${(minutes ~/ 60).toString().padLeft(2, "0")}';
        if (letter == 'X' && width == 1) return prefix;
        final separator = letter == 'X' && width >= 3 ? ':' : '';
        return '$prefix$separator${(minutes % 60).toString().padLeft(2, "0")}';
      default:
        return letter * width;
    }
  }
}

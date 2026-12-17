import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/legado/legado_replay.dart';
import 'package:zero_player/features/books/data/legado/legado_script_date.dart';

void main() {
  String format(
    int time,
    String pattern, {
    int? offset = 0,
    String locale = 'zh-CN',
  }) => legadoDateText(pattern, [time, offset], locale: locale);

  test('timeFormat keeps local wall time and the default Legado layout', () {
    final local = DateTime(2026, 3, 21, 19, 5);
    expect(
      format(local.millisecondsSinceEpoch, 'yyyy/MM/dd HH:mm', offset: null),
      '2026/03/21 19:05',
    );
  });

  test('timeFormatUTC uses raw milliseconds, quotes, ISO and RFC offsets', () {
    const pattern = "yyyy-MM-dd'T'HH:mm:ss.SSSXXX X XX Z";
    expect(
      format(12, pattern, offset: 20700000),
      '1970-01-01T05:45:00.012+05:45 +05 +0545 +0545',
    );
    expect(
      format(0, pattern, offset: -12600000),
      '1969-12-31T20:30:00.000-03:30 -03 -0330 -0330',
    );
    expect(format(0, pattern), '1970-01-01T00:00:00.000Z Z Z +0000');
    expect(
      format(12, "'' 'O''clock' k h K H S SS SSS SSSS"),
      "' O'clock 24 12 0 0 12 12 012 0012",
    );
  });

  test(
    'calendar labels and week numbers agree with the Chinese and US formats',
    () {
      const pattern = 'yyyy YYYY w W F D u EEEE MMMM a';
      expect(
        format(1735516800100, pattern),
        '2024 2025 1 6 5 365 1 星期一 十二月 上午',
      );
      expect(
        format(1735516800100, pattern, locale: 'en-US'),
        '2024 2025 1 5 5 365 1 Monday December AM',
      );
      expect(format(951782400000, 'yyyy MMM d D E'), '2000 2月 29 60 周二');
      expect(format(-1, 'yy M d h a'), '69 12 31 11 下午');
    },
  );

  test('bad timestamp inputs and excessive output fields stay empty', () {
    expect(legadoDateText('yyyy', [double.nan, 0]), isEmpty);
    expect(legadoDateText('yyyy', [0, double.infinity]), isEmpty);
    expect(legadoDateText('yyyy', [null, null]), isEmpty);
    expect(legadoDateText('yyyy', [-9223372036854775808, 0]), isEmpty);
    expect(format(0, 'H' * 1025), isEmpty);
    expect(format(0, 'yyyy', offset: 86400001), isEmpty);
  });

  test(
    'replayed samples rewind independently and the next request extends the sequence',
    () {
      final first = LegadoReplay();
      final time = first.now();
      final samples = [first.random(), first.random()];
      final second = LegadoReplay()..resumeFrom(first);
      expect(second.random(), samples.first);
      expect(second.now(), time);
      expect(second.random(), samples.last);
      final extra = second.random();
      final third = LegadoReplay()..resumeFrom(second);
      expect(
        [third.random(), third.random(), third.random()],
        [...samples, extra],
      );
      expect(third.now(), time);
    },
  );
}

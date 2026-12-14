import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/live/domain/channel_search.dart';
import 'package:zero_player/features/live/domain/live_channel.dart';
import 'package:zero_player/features/live/domain/live_health.dart';
import 'package:zero_player/features/live/domain/live_metadata.dart';
import 'package:zero_player/features/live/presentation/live_channel_filters.dart';

void main() {
  test('numbered station aliases, frequency and independent words', () {
    const station = LiveChannel(
      id: 'a',
      listId: 's',
      name: '音乐 FM-101.7',
      group: '华东',
      urls: [],
    );
    expect(ChannelSearch('  华东  FM 101.7  音乐 ').matches(station), isTrue);
    expect(ChannelSearch('fm101.7 华北').matches(station), isFalse);
    expect(
      ChannelSearch('fm101.7 伴听').matches(station, tags: ['电视伴听']),
      isTrue,
    );
    const plus = LiveChannel(id: 'b', listId: 's', name: 'CCTV-5+', urls: []);
    const regular = LiveChannel(id: 'c', listId: 's', name: 'CCTV-5', urls: []);
    for (final word in ['中央 5＋', '央视5plus', 'CCTV-5 +', '体育赛事']) {
      expect(ChannelSearch(word).matches(plus), isTrue, reason: word);
      expect(ChannelSearch(word).matches(regular), isFalse, reason: word);
    }
  });

  test(
    'merged public fields match across entries without searching private request data',
    () {
      final merged = LiveChannel(
        id: 'merged',
        listId: 's',
        name: 'CCTV-5 体育',
        urls: [Uri.parse('https://test.invalid/private')],
        headers: const {'Referer': 'secret'},
        members: const [
          LiveChannel(
            id: 'a',
            listId: 's',
            name: '频道别名',
            urls: [],
            listName: '订阅甲',
            group: '专线',
          ),
          LiveChannel(
            id: 'b',
            listId: 'b',
            name: '央视5',
            urls: [],
            metadata: LiveMetadata(
              languages: ['zh'],
              countries: ['CN'],
              resolution: '1920x1080',
            ),
          ),
        ],
      );
      const filter = LiveChannelFilter(language: 'zh');
      expect(filter.apply([merged], '央视', 'CCTV5 频道别名 订阅甲 专线 zh 1080 CN'), [
        merged,
      ]);
      expect(filter.apply([merged], '卫视', 'CCTV5'), isEmpty);
      expect(
        filter.apply(
          [merged.withHealth(const LiveHealth(enabled: false))],
          '全部',
          'CCTV5',
        ),
        isEmpty,
      );
      for (final query in ['private', 'secret', 'invalid']) {
        expect(ChannelSearch(query).matches(merged), isFalse);
      }
    },
  );
}

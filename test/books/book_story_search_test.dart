import 'dart:convert';

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/domain/book_search.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';

import '../../test_support/book_story_search_fixture.dart';

typedef _Scenario = ({
  String category,
  String query,
  int through,
  List<String> expected,
});

const _scenarios = <_Scenario>[
  (category: '别名', query: '青姐', through: 2, expected: [searchGuard]),
  (category: '别名', query: '青姐　铜钥', through: 2, expected: [searchGuard]),
  (category: '别名', query: '青姐，铜钥', through: 2, expected: [searchGuard]),
  (category: '别名', query: 'north 铜钥', through: 2, expected: [searchGuard]),
  (
    category: '姓名',
    query: '阿青',
    through: 2,
    expected: [searchGuard, searchBoatman],
  ),
  (category: '姓名', query: '北门的阿青', through: 2, expected: [searchGuard]),
  (category: '姓名', query: '河口 阿青', through: 2, expected: [searchBoatman]),
  (category: '跨卷', query: '第２章 船工青', through: 2, expected: [searchBoatman]),
  (category: '跨卷', query: '第二卷 青姐', through: 2, expected: []),
  (category: '跨卷', query: '第二卷 青姐', through: 3, expected: [searchReturn]),
  (category: '跨卷', query: '南塔密钥', through: 2, expected: []),
  (category: '跨卷', query: '南塔密钥', through: 3, expected: [searchFuture]),
  (category: '跨卷', query: '下一节 回港', through: 3, expected: [searchOutline]),
  (
    category: '代词',
    query: '她',
    through: 2,
    expected: [searchGuard, searchMessenger, searchBoatman],
  ),
  (category: '代词', query: '青姐 她', through: 2, expected: [searchGuard]),
  (category: '代词', query: '她 转交船牌', through: 2, expected: [searchBoatman]),
  (category: '代词', query: '他 追船', through: 2, expected: []),
  (category: '代词', query: '青姐 船牌', through: 2, expected: []),
];

Iterable<({int chapter, BookStoryEntry entry})> _visible(int through) sync* {
  for (final MapEntry(key: chapter, value: entries)
      in storySearchNotes.entries) {
    if (chapter > through) continue;
    for (final entry in entries) {
      if (entry.visibleThrough(through)) yield (chapter: chapter, entry: entry);
    }
  }
}

List<String> _literalResults(_Scenario scenario) => [
  for (final item in _visible(scenario.through))
    if (item.entry.searchable.contains(scenario.query.trim().toLowerCase()))
      item.entry.content,
];

void main() {
  test(
    'measures the original literal lookup on supervised synthetic notes',
    () {
      final results = [
        for (final scenario in _scenarios)
          {
            'category': scenario.category,
            'query': scenario.query,
            'through': scenario.through,
            'expected': scenario.expected,
            'actual': _literalResults(scenario),
          },
      ];
      debugPrintSynchronously('ZP_STORY_SEARCH_LITERAL ${jsonEncode(results)}');
      expect(_literalResults(_scenarios.first), _scenarios.first.expected);
      expect(_literalResults(_scenarios[9]), isEmpty);
      expect(_literalResults(_scenarios[13]), _scenarios[13].expected);
    },
  );

  test('combines saved identities, chapter labels and evidence within scope', () {
    final results = <Map<String, Object>>[];
    for (final scenario in _scenarios) {
      final query = BookStoryQuery(scenario.query);
      final actual = [
        for (final item in _visible(scenario.through))
          if (query.matches(
            item.entry,
            chapterTitle: storySearchChapters[item.chapter]!,
          ))
            item.entry.content,
      ];
      expect(
        actual,
        scenario.expected,
        reason:
            '${scenario.category} ${scenario.query} through ${scenario.through}',
      );
      results.add({
        'category': scenario.category,
        'query': scenario.query,
        'through': scenario.through,
        'expected': scenario.expected,
        'literal': _literalResults(scenario),
        'actual': actual,
      });
    }
    debugPrintSynchronously('ZP_STORY_SEARCH_SCOPED ${jsonEncode(results)}');
  });
}

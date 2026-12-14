import 'dart:math';

import 'package:zero_player/features/books/application/book_work_stage.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';

const stageHistoryChapterCount = 10000;
const stageHistoryGroupCount = 834;

String stageHistoryTaskId(int index) =>
    versionTextDigest('fixture-task-$index');

List<Map<String, Object?>> stageHistoryFixture({
  required String branch,
  required String outlineChapter,
}) => [
  for (var index = 0; index < stageHistoryGroupCount; index++)
    _record(index, branch, outlineChapter),
];

Map<String, Object?> _record(int index, String branch, String outlineChapter) {
  const limit = BookWorkStageScope.maxChapters;
  final first = index * limit + 1;
  final last = min(first + limit - 1, stageHistoryChapterCount);
  final saved = index < stageHistoryGroupCount - 1;
  final count = last - first + 1;
  return {
    'version': 1,
    'id': stageHistoryTaskId(index),
    'plan': versionTextDigest('fixture-plan-$index'),
    'branch': branch,
    'head': versionTextDigest('fixture-head-$index'),
    'outline': versionTextDigest('fixture-outline'),
    'outlineChapter': outlineChapter,
    'provider': versionTextDigest('fixture-provider'),
    'template': null,
    'scope': BookWorkStageScope(
      range: (first: first, last: last, factsFrom: first),
      dependencies: const {},
      budget: const BookAssistantBudget(requests: limit),
    ).toJson(),
    'usage': saved ? [count, 1000 * count] : [0, 0],
    'completed': [
      if (saved)
        for (var number = first; number <= last; number++) number,
    ],
    if (saved)
      'adopted': [branch, versionTextDigest('fixture-revision-$index')],
    'updated': index + 1,
  };
}

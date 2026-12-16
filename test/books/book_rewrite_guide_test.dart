import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/domain/book_work_trial_direction.dart';
import 'package:zero_player/features/books/presentation/book_rewrite_guide.dart';
import 'package:zero_player/features/books/presentation/book_rewrite_scope.dart';

void main() {
  test(
    'passages preserve exact offsets, internal blank lines and repeated words',
    () {
      const heading = '第一章\n\n';
      const text = '$heading信使到达。\r\n \n信使到达。\n门开了。\n';
      final ranges = bookRewritePassages(text, heading.length).toList();
      expect(ranges, hasLength(3));
      expect(ranges[1].start, text.lastIndexOf('信使到达。'));
      expect(
        text.substring(ranges.first.start, ranges[1].end),
        '信使到达。\r\n \n信使到达。',
      );
      expect(text.substring(ranges.last.start, ranges.last.end), '门开了。');
    },
  );

  test('a long paragraph keeps both halves of a surrogate pair together', () {
    const limit = BookReadingAssistant.maxQuoteLength;
    final body = '${'字' * (limit - 1)}😊尾';
    final ranges = bookRewritePassages(body, 0).toList();
    expect(ranges, hasLength(2));
    expect(ranges.first.end, limit - 1);
    expect(body.substring(ranges.last.start), '😊尾');
  });

  test(
    'cancelled suggestions cannot replace a later reviewed choice',
    () async {
      final guide = BookRewriteGuide();
      addTearDown(guide.dispose);
      final lateReply = Completer<List<BookWorkTrialDirection>>();
      late CancellationToken first;
      final waiting = guide.suggest((token) {
        first = token;
        return lateReply.future;
      });
      expect(guide.busy, isTrue);
      guide.reset();
      expect(first.isCancelled, isTrue);
      final valid = BookWorkTrialDirection.decode(
        '[{"title":"等一等？","impact":"多出一刻。","direction":"原地等待。"},'
        '{"title":"回家？","impact":"当晚能到家。","direction":"现在回家。"}]',
      );
      await guide.suggest((_) async => valid);
      guide.choose(valid.last);
      guide.chooseEnding(BookRewriteEnding.subtle);
      lateReply.complete(valid.reversed.toList());
      await waiting;
      expect(guide.options, valid);
      expect(guide.compose('保留对话。'), contains('现在回家。'));
      expect(guide.compose('保留对话。'), isNot(contains('原地等待。')));
      expect(
        guide.compose('保留对话。'),
        contains(BookRewriteEnding.subtle.instruction),
      );
      expect(guide.busy, isFalse);
    },
  );

  test(
    'invalid advice shows a recoverable message and never becomes a draft',
    () async {
      final guide = BookRewriteGuide();
      addTearDown(guide.dispose);
      await guide.suggest(
        (_) async => BookWorkTrialDirection.decode('没有按约定返回的结果'),
      );
      expect(guide.error, isNotNull);
      expect(guide.options, isEmpty);
      expect(guide.compose('我自己写'), '我自己写');
      final long = '字' * BookReadingAssistant.maxInputLength;
      expect(guide.question(long), long);
    },
  );
}

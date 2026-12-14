import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/live/application/live_probe_batch.dart';
import 'package:zero_player/features/live/domain/live_channel.dart';
import 'package:zero_player/features/live/domain/live_health.dart';

const _ok = LiveHealth(availability: LiveAvailability.responding);
LiveChannel _entry(String id) =>
    LiveChannel(id: id, listId: 'list', name: id, urls: []);

void main() {
  test(
    'parallel stop keeps committed results and resumes interrupted and queued entries once',
    () async {
      final started = Completer<void>();
      final calls = <String>[];
      final batch = LiveProbeBatch(
        [
          for (final id in ['a', 'b', 'c', 'd']) _entry(id),
        ],
        check: (channel, token) async {
          calls.add(channel.id);
          if (calls.length == 2 || calls.length == 3) {
            if (calls.length == 3) started.complete();
            final stopped = Completer<void>();
            token.listen(stopped.complete);
            await stopped.future;
            if (channel.id == 'b') token.check();
          }
          return _ok;
        },
      );
      addTearDown(batch.dispose);
      final run = batch.run(ProbeScope.all, 2);
      await started.future;
      await batch.run(ProbeScope.all, 4);
      batch.stop();
      await run;
      expect(batch.canResume, isTrue);
      expect(batch.completed, 2);
      expect(batch.problems, 0);
      await batch.run(ProbeScope.remaining, 2);
      expect(calls, ['a', 'b', 'c', 'b', 'd']);
      expect(batch.responding, 4);
      expect(batch.canResume, isFalse);
    },
  );

  _retryTests();
}

void _retryTests() {
  test(
    'retry replaces failures, excludes removed members and preserves successes',
    () async {
      final calls = <String>[];
      var retry = false;
      final batch = LiveProbeBatch(
        [
          LiveChannel(
            id: 'group',
            listId: 's',
            name: 'group',
            urls: [],
            members: [
              for (final id in ['ok', 'err', 'invalid', 'uncertain', 'removed'])
                _entry(id),
              _entry('ignored').withHealth(const LiveHealth(removed: true)),
            ],
          ),
          _entry('ok'),
        ],
        check: (channel, token) async {
          calls.add(channel.id);
          if (retry) return _ok;
          return switch (channel.id) {
            'err' => throw StateError('write failed'),
            'invalid' || 'removed' => const LiveHealth(
              availability: LiveAvailability.unavailable,
            ),
            'uncertain' => const LiveHealth(
              availability: LiveAvailability.inconclusive,
            ),
            _ => _ok,
          };
        },
      );
      addTearDown(batch.dispose);
      await batch.run(ProbeScope.all, 1);
      expect(batch.completed, 5);
      expect(batch.failed, 1);
      expect(batch.problems, 4);
      expect(batch.unavailable, {'invalid', 'removed'});
      batch.removed(['removed']);
      expect(batch.total, 4);
      retry = true;
      calls.clear();
      await batch.run(ProbeScope.problems, 1);
      expect(calls, ['err', 'invalid', 'uncertain']);
      expect(batch.problems, 0);
      expect(batch.responding, 4);
      expect(batch.status('removed'), '已移除');
      await batch.run(ProbeScope.all, 1);
      expect(calls, isNot(contains('removed')));
    },
  );

  test(
    'revoked module access interrupts workers and prevents restart',
    () async {
      final access = CancellationToken();
      var count = 0;
      final batch = LiveProbeBatch(
        [_entry('a'), _entry('b')],
        access: access,
        check: (channel, token) async {
          count++;
          access.cancel();
          token.check();
          return _ok;
        },
      );
      addTearDown(batch.dispose);
      await batch.run(ProbeScope.all, 1);
      await batch.run(ProbeScope.remaining, 1);
      expect(count, 1);
      expect(batch.completed, 0);
      expect(batch.running, isFalse);
    },
  );
}

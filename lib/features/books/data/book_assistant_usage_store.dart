import '../../../core/persistence/metadata_domain.dart';

import '../domain/book_assistant.dart';
import 'book_store.dart';

/// Installation-local daily limits and reservations shared by a provider's uses.
final class BookAssistantUsageStore {
  const BookAssistantUsageStore(this.store, this.providerId, this.budget);

  final BookStore store;
  final String providerId;
  final BookAssistantBudget budget;

  Future<void> reserve(
    int characters, {
    int requests = 1,
    required String limitMessage,
  }) async {
    if (!store.db.hasActiveTransaction || characters < 1 || requests < 1) {
      throw StateError(
        'Assistant usage reservations require an active transaction',
      );
    }
    final key = _usageKey();
    final counters = await _readUsage(key);
    final total = counters.requests + requests;
    final units = counters.characters + characters;
    if (total > counters.budget.requests ||
        units > counters.budget.characters) {
      throw FormatException(limitMessage);
    }
    await store.write(key, {'requests': total, 'characters': units});
  }

  Future<BookAssistantUsage> usage() => _readUsage(_usageKey());

  Future<void> setLimits(BookAssistantBudget limits, void Function() check) =>
      store.db.atomic(
        () async {
          check();
          if (limits.requests < 1 ||
              limits.requests > budget.requests ||
              limits.characters < 1 ||
              limits.characters > budget.characters) {
            throw FormatException(
              '次数范围为 1–${budget.requests}，字符范围为 1–${budget.characters}',
            );
          }
          await store.write(_limitsKey, {
            'requests': limits.requests,
            'characters': limits.characters,
          });
          store.db.beforeCommit(check);
        },
        tables: {'app_meta'},
        metadataDomains: {MetadataDomain.books},
      );

  String get _limitsKey => 'books_assistant_limits:$providerId';

  String _usageKey() {
    final day = DateTime.now().toUtc().toIso8601String().substring(0, 10);
    return 'books_assistant_budget:$providerId:$day';
  }

  Future<BookAssistantUsage> _readUsage(String key) async {
    final (requests, characters) = switch (await store.read(key)) {
      null => (0, 0),
      {'requests': final int count, 'characters': final int units}
          when count >= 0 && units >= 0 =>
        (count, units),
      _ => throw const FormatException('助手用量记录损坏'),
    };
    final limits = switch (await store.read(_limitsKey)) {
      null => budget,
      {'requests': final int count, 'characters': final int units}
          when count > 0 && units > 0 =>
        BookAssistantBudget(
          requests: count.clamp(1, budget.requests),
          characters: units.clamp(1, budget.characters),
        ),
      _ => throw const FormatException('助手用量上限记录损坏'),
    };
    return (requests: requests, characters: characters, budget: limits);
  }
}

part of 'book_store.dart';

extension BookStoreWorkHistory on BookStore {
  static const _selectionHistoryPageSize = 64;

  Future<Map<String, Object?>> readWorkStoryRecords(
    Book book,
    Iterable<String> requested,
    void Function() check, {
    String? kind,
  }) async {
    final keys = requested.toSet().toList(growable: false);
    if (keys.isEmpty) return const {};
    if (!db.hasActiveTransaction) {
      throw StateError('Work story reads require a transaction');
    }
    check();
    final records = <String, Object?>{};
    if (await isPrivateBook(book.id)) {
      for (final key in keys) {
        check();
        final value = await readBookValue(book, key);
        final matches = switch (value) {
          {'entry': {'kind': final String saved}} => saved == kind,
          _ => false,
        };
        if (kind == null || matches) records[key] = value;
      }
    } else {
      for (
        var first = 0;
        first < keys.length;
        first += _selectionHistoryPageSize
      ) {
        check();
        final batch = keys.sublist(
          first,
          (first + _selectionHistoryPageSize).clamp(first, keys.length),
        );
        final predicate = kind == null
            ? ''
            : r" AND json_extract(value,'$.entry.kind')=?";
        final rows = await db.rows(
          'SELECT key,value FROM app_meta WHERE key IN (${_markers(batch)})$predicate',
          [...batch, ?kind],
        );
        for (final row in rows) {
          records[row['key'] as String] = jsonDecode(row['value'] as String);
        }
      }
    }
    check();
    return records;
  }

  /// Loads the next bounded segment of a public edition's effective ancestry.
  /// The caller still validates each record before using its references.
  Future<List<({String revision, Object? value})>> readWorkSelectionHistory(
    Book book,
    String revision,
    void Function() check,
  ) async {
    if (!db.hasActiveTransaction) {
      throw StateError('Work history reads require a transaction');
    }
    final prefix = 'books_variants:${book.id}:work:history:';
    check();
    if (await isPrivateBook(book.id)) {
      final value = await readBookValue(book, '$prefix$revision');
      check();
      return [(revision: revision, value: value)];
    }
    check();
    final rows = await db.rows(
      r'''
      WITH RECURSIVE history(revision, value, depth) AS (
        SELECT ?, value, 1 FROM app_meta WHERE key = ? || ?
        UNION ALL
        SELECT substr(next.key, ?), next.value, history.depth + 1
        FROM history
        JOIN app_meta AS next ON next.key = ? || CASE
          WHEN json_valid(history.value) THEN
            coalesce(json_extract(history.value, '$[5].restoredFrom'),
                     json_extract(history.value, '$[0]'))
        END
        WHERE history.depth < ?
      )
      SELECT revision, value FROM history ORDER BY depth
      ''',
      [
        revision,
        prefix,
        revision,
        prefix.length + 1,
        prefix,
        _selectionHistoryPageSize,
      ],
    );
    check();
    return [
      for (final row in rows)
        (
          revision: row['revision'] as String,
          value: jsonDecode(row['value'] as String),
        ),
    ];
  }
}

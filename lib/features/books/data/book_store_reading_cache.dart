part of 'book_store.dart';

extension _BookReadingCache on BookStore {
  String _readingCacheKey(Book book, BookChapter chapter) =>
      'books_read_cache:${book.id}:${chapter.id}';

  Future<String?> _readingCache(
    Book book,
    BookChapter chapter,
    void Function(String)? onContentTitle,
  ) async {
    // Reading caches stay in memory only for private books so the plaintext
    // cannot outlive the unlocked session in the database.
    if (await isPrivateBook(book.id)) return null;
    final raw = await read(_readingCacheKey(book, chapter));
    if (raw is String) return raw;
    if (raw is! Map ||
        raw['catalogTitle'] != chapter.ruleTitle ||
        raw['body'] is! String ||
        raw['title'] is! String) {
      return null;
    }
    onContentTitle?.call(raw['title'] as String);
    return raw['body'] as String;
  }

  Future<void> _cacheReading(
    Book book,
    BookChapter chapter,
    String text, {
    void Function()? validate,
  }) async {
    if (await isPrivateBook(book.id)) return;
    final value = jsonEncode(
      chapter.catalogTitle.isEmpty
          ? text
          : {
              'body': text,
              'catalogTitle': chapter.catalogTitle,
              'title': chapter.title,
            },
    );
    final size = utf8.encode(value).length;
    if (size > 2 * 1024 * 1024) return;
    await db.atomic(() async {
      if (vault.isPrivate(book.id)) return;
      validate?.call();
      final key = _readingCacheKey(book, chapter);
      await db.customStatement(
        'INSERT OR REPLACE INTO app_meta(key,value) VALUES(?,?)',
        [key, value],
      );
      final rows = await db.rows(
        "SELECT key,length(CAST(value AS BLOB)) AS bytes FROM app_meta "
        "WHERE key GLOB 'books_read_cache:*' ORDER BY rowid DESC",
      );
      var used = 0;
      for (final row in rows) {
        used += row['bytes'] as int;
        if (used > 24 * 1024 * 1024) {
          await db.customStatement('DELETE FROM app_meta WHERE key=?', [
            row['key'],
          ]);
        }
      }
      validate?.call();
    }, tables: {'app_meta'});
  }
}

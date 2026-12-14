part of 'book_store.dart';

extension _BookStoreProofRecords on BookStore {
  String _provenPointer(String type, Book book, BookChapter chapter) =>
      'books_proven_${type}_current:${book.id}:${chapter.id}';

  String _provenRecord(
    String type,
    Book book,
    BookChapter chapter,
    String hash,
  ) => 'books_proven_${type}_record:${book.id}:${chapter.id}:$hash';

  Future<void> _writeProven(
    String type,
    Book book,
    BookChapter chapter,
    Map<String, Object?> value,
    Future<void> Function() validate,
  ) async {
    final encoded = jsonEncode(value);
    final bytes = utf8.encode(encoded);
    final hash = sha256.convert(bytes).toString();
    await vault.ensureLoaded();
    await db.atomic(
      () async {
        final private = vault.isPrivate(book.id);
        if (private && !vault.unlocked) throw const VaultLockedException();
        await validate();
        if (type == 'text') {
          final key = _provenRecord(type, book, chapter, hash);
          if (private) {
            await vault.write(key, value);
            await vault.write(_provenPointer(type, book, chapter), {
              'hash': hash,
            });
            await _requirePrivateCapacity();
          } else {
            final existing = await db.rows(
              'SELECT 1 FROM app_meta WHERE key=?',
              [key],
            );
            if (existing.isEmpty) {
              final used = await _offlineTextBytes();
              if (used + bytes.length > BookResourceLimits.offlineTextBytes) {
                throw const FormatException('离线正文空间已满');
              }
            }
            await db.write(
              'INSERT OR IGNORE INTO app_meta(key,value) VALUES(?,?)',
              [key, encoded],
            );
            await write(_provenPointer(type, book, chapter), {'hash': hash});
          }
        } else {
          if (private) {
            await vault.write(_provenRecord(type, book, chapter, hash), value);
            await vault.write(_provenPointer(type, book, chapter), {
              'hash': hash,
            });
            await _requirePrivateCapacity();
          } else {
            await db.write(
              'INSERT OR IGNORE INTO app_meta(key,value) VALUES(?,?)',
              [_provenRecord(type, book, chapter, hash), encoded],
            );
            await write(_provenPointer(type, book, chapter), {'hash': hash});
          }
        }
        await validate();
      },
      tables: {'app_meta'},
      metadataDomains: {MetadataDomain.books},
    );
  }

  Future<int> _offlineTextBytes() async =>
      (await db.rows(
            'SELECT COALESCE(SUM(length(CAST(value AS BLOB))),0) AS bytes '
            'FROM app_meta INDEXED BY app_meta_book_text_bytes '
            "WHERE key GLOB 'books_text:*' OR key GLOB 'books_proven_text_record:*'",
          )).single['bytes']
          as int;

  Future<Map?> _readProven(
    String type,
    Book book,
    BookChapter chapter, {
    String? fingerprint,
  }) async {
    final private = await isPrivateBook(book.id);
    if (private && !vault.unlocked) return null;
    try {
      final pointer = fingerprint != null
          ? {'hash': fingerprint}
          : private
          ? await vault.read(_provenPointer(type, book, chapter))
          : await read(_provenPointer(type, book, chapter));
      if (pointer == null) return null;
      final hash = pointer is Map ? pointer['hash'] : null;
      if (hash is! String || !BookStore._proofHash.hasMatch(hash)) {
        throw const FormatException('离线内容来源记录损坏');
      }
      if (private) {
        final value = await vault.read(
          _provenRecord(type, book, chapter, hash),
        );
        if (value is! Map) throw const FormatException('离线内容来源记录缺失');
        if (sha256.convert(utf8.encode(jsonEncode(value))).toString() != hash) {
          throw const FormatException('离线内容来源记录损坏');
        }
        return value;
      }
      final records = await db.rows('SELECT value FROM app_meta WHERE key=?', [
        _provenRecord(type, book, chapter, hash),
      ]);
      if (records.length != 1) throw const FormatException('离线内容来源记录缺失');
      return _decodeProvenRecord(records.single['value'] as String, hash);
    } on FormatException {
      rethrow;
    } on Object {
      throw const FormatException('离线内容来源记录损坏');
    }
  }

  Map _decodeProvenRecord(String encoded, String fingerprint) {
    if (sha256.convert(utf8.encode(encoded)).toString() != fingerprint) {
      throw const FormatException('离线内容来源记录损坏');
    }
    final value = jsonDecode(encoded);
    if (value is! Map) throw const FormatException('离线内容来源记录损坏');
    return value;
  }
}

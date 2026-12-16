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
    Future<void> Function() validate, {
    void Function()? checkBeforeCommit,
  }) async {
    final encoded = jsonEncode(value);
    final hash = sha256.convert(utf8.encode(encoded)).toString();
    final key = _provenRecord(type, book, chapter, hash);
    final pointer = _provenPointer(type, book, chapter);
    await _commitProofs(() async {
      final private = vault.isPrivate(book.id);
      if (private && !vault.unlocked) throw const VaultLockedException();
      await validate();
      if (private) {
        await vault.write(key, value);
        await vault.write(pointer, {'hash': hash});
        await _requirePrivateCapacity();
      } else if (type == 'text') {
        await _writePublicTextProofs([
          key,
          encoded,
          pointer,
          jsonEncode({'hash': hash}),
        ]);
      } else {
        await db.write(
          'INSERT OR IGNORE INTO app_meta(key,value) VALUES(?,?)',
          [key, encoded],
        );
        await write(pointer, {'hash': hash});
      }
      if (checkBeforeCommit == null) {
        await validate();
      } else {
        db.beforeCommit(checkBeforeCommit);
      }
    });
  }

  Future<void> _commitProofs(Future<void> Function() publish) async {
    await vault.ensureLoaded();
    try {
      await db.atomic(
        publish,
        tables: {'app_meta'},
        metadataDomains: {MetadataDomain.books},
      );
    } catch (error) {
      if (isSqliteDiskFull(error)) throw const BookStorageFull.disk();
      rethrow;
    }
  }

  /// Every four values are a content-addressed record and its pointer.
  /// A retry can repair damaged bytes under the same hash, while distinct
  /// versions stay pinned. Count the resulting bytes before committing.
  Future<void> _writePublicTextProofs(List<String> pairs) async {
    final values = List.filled(pairs.length ~/ 2, '(?,?)').join(',');
    await db.customStatement(
      'INSERT INTO app_meta(key,value) VALUES $values '
      'ON CONFLICT(key) DO UPDATE SET value=excluded.value '
      'WHERE app_meta.value <> excluded.value',
      pairs,
    );
    if (await _offlineTextBytes() > BookResourceLimits.offlineTextBytes) {
      throw const BookStorageFull();
    }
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

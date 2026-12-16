part of 'book_store.dart';

typedef ProvenBookTextVersion = ({String fingerprint, ProvenBookText text});

extension BookStoreTextBatch on BookStore {
  static const chapterLimit = 32;
  static const _inlineRecordBytes = 64 * 1024;

  /// Publish a bounded group of plain TXT proofs and their current pointers
  /// together. Identical records consume no extra quota, and older versions
  /// remain addressable by pinned readers.
  Future<void> savePublicTextBatch(
    Book book,
    List<({String body, BookDownloadEvidence evidence})> rows, {
    required Future<void> Function() validate,
    required void Function() check,
  }) async {
    if (rows.isEmpty || rows.length > chapterLimit) {
      throw ArgumentError('Invalid text batch size');
    }
    final pairs = <String>[];
    for (final row in rows) {
      final proof = row.evidence;
      final chapter = proof.targetChapter;
      if (!proof.describes(book, chapter)) {
        throw const FormatException('离线内容与来源记录不一致');
      }
      final encoded = jsonEncode({
        'body': row.body,
        'evidence': proof.toJson(),
      });
      final hash = sha256.convert(utf8.encode(encoded)).toString();
      pairs.addAll([
        _provenRecord('text', book, chapter, hash),
        encoded,
        _provenPointer('text', book, chapter),
        jsonEncode({'hash': hash}),
      ]);
    }
    void requirePublic() {
      check();
      if (vault.isPrivate(book.id)) throw const VaultLockedException();
    }

    await _commitProofs(() async {
      requirePublic();
      await validate();
      await _writePublicTextProofs(pairs);
      db.beforeCommit(requirePublic);
    });
  }

  /// Visits current or pinned public proofs inside the caller's transaction. Large
  /// records are loaded one at a time to bound the buffered SQLite response.
  /// With [pinnedProofs], chapters outside the map have no eligible proof.
  Future<void> visitPublicProvenTextBatch(
    Book book,
    List<BookChapter> chapters,
    void Function() check,
    Future<void> Function(int index, ProvenBookTextVersion?) visit, {
    Map<String, String>? pinnedProofs,
  }) async {
    if (!db.hasActiveTransaction || chapters.length > chapterLimit) {
      throw StateError('Public text reads require a bounded transaction');
    }
    check();
    if (chapters.isEmpty) return;
    if (await isPrivateBook(book.id)) {
      throw const FormatException('此检索范围只能读取普通书架作品');
    }
    check();

    final fingerprints =
        pinnedProofs ?? await _currentTextBatchProofs(book, chapters);
    check();
    final keys = <int, ({String fingerprint, String key})>{
      for (final (index, chapter) in chapters.indexed)
        if (fingerprints[chapter.id] case final hash?
            when BookStore._proofHash.hasMatch(hash))
          index: (
            fingerprint: hash,
            key: _provenRecord('text', book, chapter, hash),
          ),
    };
    final records = await _inlineProofRows(keys.values.map((item) => item.key));
    check();
    for (final (index, chapter) in chapters.indexed) {
      check();
      ProvenBookTextVersion? version;
      if (keys[index] case final item? when records.containsKey(item.key)) {
        try {
          final encoded = records[item.key] ?? await _readLargeProof(item.key);
          check();
          final value = _decodeProvenRecord(encoded, item.fingerprint);
          version = (
            fingerprint: item.fingerprint,
            text: _decodeProvenText(book, chapter, value),
          );
        } on FormatException {
          check();
        }
      }
      await visit(index, version);
    }
    check();
  }

  Future<Map<String, String>> _currentTextBatchProofs(
    Book book,
    List<BookChapter> chapters,
  ) async {
    final chaptersByPointer = {
      for (final chapter in chapters)
        _provenPointer('text', book, chapter): chapter.id,
    };
    final keys = chaptersByPointer.keys.toList(growable: false);
    final pointers = await db.rows(
      'SELECT key,value FROM app_meta WHERE key IN (${_markers(keys)}) '
      "AND typeof(value)='text'",
      keys,
    );
    final fingerprints = <String, String>{};
    for (final row in pointers) {
      try {
        fingerprints[chaptersByPointer[row['key']]!] = _textFingerprint(
          jsonDecode(row['value'] as String),
        );
      } on FormatException {
        // A damaged pointer makes only its own chapter ineligible.
      }
    }
    return fingerprints;
  }

  Future<Map<String, String?>> _inlineProofRows(Iterable<String> keys) async {
    final records = keys.toSet().toList(growable: false);
    if (records.isEmpty) return const {};
    final rows = await db.rows(
      'SELECT key, CASE WHEN length(CAST(value AS BLOB)) <= ? THEN value END AS value '
      'FROM app_meta WHERE key IN (${_markers(records)}) '
      "AND typeof(value)='text'",
      [_inlineRecordBytes, ...records],
    );
    return {
      for (final row in rows) row['key'] as String: row['value'] as String?,
    };
  }

  Future<String> _readLargeProof(String key) async {
    final rows = await db.rows('SELECT value FROM app_meta WHERE key=?', [key]);
    if (rows.length != 1) throw const FormatException('离线内容来源记录缺失');
    return rows.single['value'] as String;
  }

  String _markers(List<String> keys) => List.filled(keys.length, '?').join(',');
}

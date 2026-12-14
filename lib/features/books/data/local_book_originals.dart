part of 'local_book_library.dart';

/// P0 original retention. TXT bytes live in a book-scoped encrypted-capable
/// record; parsed/filtered text is never presented as the original file.
extension LocalBookOriginals on LocalBookLibrary {
  String _originalKey(Book book) => 'books_original:${book.id}';

  Future<void> withWorkOriginal(
    Book book,
    CancellationToken token,
    Future<void> Function(
      BookArchiveOriginal,
      void Function(),
      void Function(BookWorkArchive),
    )
    use,
  ) => _useOriginal(book, token, (identity, bytes, parsed, check) {
    if (identity.format != 'txt') {
      throw const FormatException('此作品包需要已登记的 TXT 原件');
    }
    return use(
      (identity: identity, bytes: bytes),
      check,
      (work) => _verifyWorkOriginal(work, identity, parsed, check),
    );
  });

  void _checkTextSignature(String extension, List<int> bytes) {
    if (extension != '.txt') return;
    final head = String.fromCharCodes(bytes.take(5));
    if (head.startsWith('%PDF-') || head.startsWith('PK\u0003\u0004')) {
      throw const FormatException('文件扩展名与真实格式不符');
    }
  }

  Future<void> _retainOriginal(
    Book book,
    String filename,
    List<int> bytes, {
    String? format,
  }) async {
    var original = BookOriginal(
      filename: filename,
      extension: p.extension(filename),
      format: format ?? book.documentFormat,
      digest: sha256.convert(bytes).toString(),
      bytes: bytes.length,
    );
    BookOriginal.fromJson(original.toJson());
    final private = await store.isPrivateBook(book.id);
    final session = private ? store.vault.captureSession() : null;
    if (session != null) {
      store.db.beforeCommit(() => store.vault.checkSession(session));
    }
    final previous = await store.readBookValue(book, _originalKey(book));
    if (previous != null) {
      final existing = BookOriginal.fromJson(previous);
      if (existing.digest != original.digest) {
        throw const FormatException('原件摘要冲突');
      }
      original = existing;
    }
    await store.writeBookValue(book, _originalKey(book), {
      ...original.toJson(),
      if (original.format == 'txt') 'content': base64Encode(bytes),
    });
    if (private) {
      final used =
          (await store.db.rows(
                'SELECT COALESCE(SUM(length(CAST(value AS BLOB))),0) AS bytes '
                "FROM app_meta WHERE key GLOB 'books_vault_data:*'",
              )).single['bytes']
              as int;
      if (used > BookResourceLimits.privateVaultBytes) {
        throw const FormatException('私密书架存储空间已满');
      }
    }
  }

  Future<BookOriginalStatus> originalStatus(Book book) async {
    final private = await store.isPrivateBook(book.id);
    if (private && !store.vault.unlocked) {
      return (state: BookOriginalState.locked, original: null);
    }
    final session = private ? store.vault.captureSession() : null;
    final BookOriginalStatus result;
    try {
      result = await _originalStatus(book);
    } on VaultLockedException {
      return (state: BookOriginalState.locked, original: null);
    }
    if (private != store.vault.isPrivate(book.id) ||
        (session != null &&
            (!store.vault.unlocked ||
                store.vault.captureSession() != session))) {
      return (state: BookOriginalState.locked, original: null);
    }
    return result;
  }

  Future<BookOriginalStatus> _originalStatus(Book book) async {
    final raw = await store.readBookValue(book, _originalKey(book));
    if (raw == null) {
      // Legacy EPUB/PDF files may remain, but their source filename is unknown.
      // Re-selection is required to register an authenticated original record.
      final format = await documentFormat(book);
      final retained =
          format != 'txt' && await documentFile(book, format).exists();
      return (
        state: retained
            ? BookOriginalState.unregistered
            : BookOriginalState.missing,
        original: null,
      );
    }
    final BookOriginal original;
    try {
      original = BookOriginal.fromJson(raw);
      if (original.digest != await _expectedOriginalDigest(book)) {
        return (state: BookOriginalState.corrupt, original: original);
      }
      if (original.format == 'txt' && raw is Map && raw['content'] is String) {
        final bytes = base64Decode(raw['content'] as String);
        if (bytes.length != original.bytes ||
            sha256.convert(bytes).toString() != original.digest) {
          return (state: BookOriginalState.corrupt, original: original);
        }
      }
    } on FormatException {
      return (state: BookOriginalState.corrupt, original: null);
    }
    final available = original.format == 'txt'
        ? raw is Map && raw['content'] is String
        : await documentFile(book, original.format).exists();
    if (available && original.format != 'txt') {
      final file = documentFile(book, original.format);
      try {
        if (await file.length() != original.bytes ||
            (await sha256.bind(file.openRead()).first).toString() !=
                original.digest) {
          return (state: BookOriginalState.corrupt, original: original);
        }
      } on FileSystemException {
        return (state: BookOriginalState.corrupt, original: original);
      }
    }
    return (
      state: available
          ? BookOriginalState.available
          : BookOriginalState.missing,
      original: original,
    );
  }

  Future<String?> _expectedOriginalDigest(Book book) async {
    if (!isArchivedBookWork(book)) return book.uri.path;
    final record = await store.readBookValue(book, _archiveKey(book));
    final digest = record is Map ? record['originalDigest'] : null;
    return digest is String && BookWorkArchive.hash.hasMatch(digest)
        ? digest
        : null;
  }

  /// Re-register an old original only when its raw SHA-256 matches the book's
  /// existing content identity. This cannot attach a reconstructed TXT.
  Future<void> replenishOriginal(
    Book book,
    File file, {
    CancellationToken? cancellation,
  }) async {
    cancellation?.check();
    _requireImportAllowed();
    if (book.sourceId != 'local' ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(book.uri.path)) {
      throw const FormatException('此记录没有可核对的原件摘要');
    }
    final bytes = await readLocalBookBytes(file, cancellation: cancellation);
    cancellation?.check();
    final extension = p.extension(file.path).toLowerCase();
    if (sha256.convert(bytes).toString() != book.uri.path ||
        extension != '.${await documentFormat(book)}') {
      throw const FormatException('所选文件与原件摘要或格式不符');
    }
    final name = p.basename(file.path);
    final format = extension.substring(1);
    if (format != 'txt' && store.db.hasActiveTransaction) {
      throw const FormatException('原件文件发布须在独立事务中执行');
    }
    final private = await store.isPrivateBook(book.id);
    final session = private ? store.vault.captureSession() : null;
    if (format != 'txt' && private) throw const ContentBlocked();
    final parsed = switch (format) {
      'epub' => await parseEpubBookOffThread(name, bytes),
      'pdf' => await parsePdfBook(name, bytes),
      _ => await parseTextBookOffThread(name, bytes),
    };
    void validate() {
      cancellation?.check();
      _requireImportAllowed();
      if (private != store.vault.isPrivate(book.id)) {
        throw const ContentBlocked();
      }
      if (session != null) store.vault.checkSession(session);
      if (!_bookAllowed(book) ||
          parsed.sections.any(
            (section) =>
                !policy.textAllowed(section.title) ||
                !policy.textAllowed(section.text),
          )) {
        throw const ContentBlocked();
      }
    }

    validate();
    Directory? staging;
    File? published;
    try {
      if (format != 'txt') {
        // This prototype must not introduce a new plaintext private original.
        if (await store.isPrivateBook(book.id)) throw const ContentBlocked();
        await documents.create(recursive: true);
        staging = await documents.createTemp('.pending-original-');
        await File(
          p.join(staging.path, 'document'),
        ).writeAsBytes(bytes, flush: true);
      }
      await store.db.atomic(() async {
        validate();
        store.db.beforeCommit(validate);
        await _retainOriginal(book, name, bytes, format: format);
        if (staging != null) {
          final target = documentFile(book, format);
          if (await target.exists()) {
            if (sha256.convert(await target.readAsBytes()).toString() !=
                book.uri.path) {
              throw const FormatException('已托管原件摘要冲突');
            }
          } else {
            validate();
            await publishFile(File(p.join(staging.path, 'document')), target);
            published = target;
          }
        }
      }, tables: {'app_meta'});
    } catch (_) {
      if (published != null && await published!.exists()) {
        await published!.delete();
      }
      rethrow;
    } finally {
      if (staging != null && await staging.exists()) {
        await staging.delete(recursive: true);
      }
    }
  }

  /// Copies original bytes through the existing cancellable publication path.
  /// Version assembly and format writers are deliberately separate operations.
  Future<void> exportOriginal(
    Book book,
    CancellationToken token, {
    ProtectedBookExport? output,
  }) => _useOriginal(
    book,
    token,
    (original, bytes, _, validate) =>
        (output ?? ProtectedBookExport()).saveBytes(
          original.filename,
          bytes,
          switch (original.format) {
            'pdf' => 'application/pdf',
            'epub' => 'application/epub+zip',
            _ => 'text/plain',
          },
          cancellation: token,
          validate: validate,
        ),
  );

  Future<void> _useOriginal(
    Book book,
    CancellationToken token,
    Future<void> Function(BookOriginal, Uint8List, LocalBook, void Function())
    use,
  ) async {
    token.check();
    _requireImportAllowed();
    final private = await store.isPrivateBook(book.id);
    final vault = store.vault;
    final session = private ? vault.captureSession() : null;
    var policyRevoked = false;
    void revokePolicy() {
      if (token.isCancelled) return;
      policyRevoked = true;
      token.cancel();
    }

    void revokeVault() {
      if (private != vault.isPrivate(book.id) ||
          (session != null && !vault.unlocked)) {
        token.cancel();
      }
    }

    void validate() {
      token.check();
      _requireImportAllowed();
      if (!_bookAllowed(book) || private != vault.isPrivate(book.id)) {
        throw const ContentBlocked();
      }
      if (session != null) vault.checkSession(session);
    }

    policy.addListener(revokePolicy);
    vault.addListener(revokeVault);
    try {
      validate();
      final raw = await store.readBookValue(book, _originalKey(book));
      if (raw == null) throw const FormatException('原文件待补齐');
      final original = BookOriginal.fromJson(raw);
      final Uint8List bytes;
      if (original.format == 'txt') {
        if (raw is! Map || raw['content'] is! String) {
          throw const FormatException('原文件待补齐');
        }
        bytes = base64Decode(raw['content'] as String);
      } else {
        bytes = await readLocalBookBytes(documentFile(book, original.format));
      }
      validate();
      if (bytes.length != original.bytes ||
          sha256.convert(bytes).toString() != original.digest ||
          original.digest != await _expectedOriginalDigest(book)) {
        throw const FormatException('原件摘要校验失败');
      }
      final parsed = switch (original.format) {
        'epub' => await parseEpubBookOffThread(original.filename, bytes),
        'pdf' => await parsePdfBook(original.filename, bytes),
        _ => await parseTextBookOffThread(original.filename, bytes),
      };
      validate();
      for (final section in parsed.sections) {
        if (!policy.textAllowed(section.title) ||
            !policy.textAllowed(section.text)) {
          throw const ContentBlocked();
        }
      }
      await use(original, bytes, parsed, validate);
    } on RequestCancelled {
      if (policyRevoked) throw const ContentBlocked();
      rethrow;
    } finally {
      policy.removeListener(revokePolicy);
      vault.removeListener(revokeVault);
    }
  }
}

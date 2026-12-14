part of 'local_book_library.dart';

extension LocalBookArchiveEditing on LocalBookLibrary {
  Future<void> backupRecoveredArchive(
    Book book,
    CancellationToken token, {
    required bool Function() visible,
    ProtectedBookExport? output,
  }) async {
    await store.vault.ensureLoaded();
    var revoked = false;
    void invalidate() => revoked = true;
    void check() {
      token.check();
      if (revoked || !visible()) throw const RequestCancelled();
      _checkWorkAccess(book);
    }

    policy.addListener(invalidate);
    try {
      final stored = await archivedWork(book, check);
      final reading = await store.collectArchiveReading(
        book,
        stored.branches,
        check: check,
        requireText: _checkArchiveText,
      );
      final work = stored.copyWith(reading: reading);
      _checkArchiveManifest(work);
      final originals = {
        for (final chapter in work.chapters) chapter.text: chapter,
      };
      final name = bookLabel(
        '${book.title} - 作品包',
        100,
      ).replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      await (output ?? ProtectedBookExport()).saveGenerated(
        '$name.${LocalBookWorkFile.extension}',
        'application/octet-stream',
        cancellation: token,
        validate: check,
        write: (stage) async {
          Future<BookWorkArchive> assemble(BookWorkArchiveWriter writer) async {
            for (final digest in work.bodyReferences) {
              final body = await _readArchivedBody(
                book,
                digest,
                originals[digest],
                check,
              );
              if (await writer.store(body) != digest) {
                throw const FormatException('作品包的正文摘要不一致');
              }
            }
            return work.copyWith(
              translations: await writeArchivedTranslations(
                store,
                book,
                work.branches,
                writer,
                recovered: true,
                check: check,
                requireText: _checkArchiveText,
              ),
            );
          }

          if (await hasArchivedOriginal(book)) {
            await withWorkOriginal(book, token, (original, require, verify) {
              verify(work);
              return BookWorkArchiveWriter.write(
                stage,
                () {
                  check();
                  require();
                },
                assemble,
                original: original,
              );
            });
          } else {
            await BookWorkArchiveWriter.write(stage, check, assemble);
          }
        },
      );
    } finally {
      policy.removeListener(invalidate);
    }
  }

  Future<({BookWorkArchive work, ArchivedWorkBranch branch})>
  adoptArchivedChapter({
    required Book book,
    required ArchivedWorkBranch source,
    required int version,
    required String chapterId,
    String? forkName,
    required String original,
    required String modified,
    required void Function() active,
    required Future<void> Function() verifyDisplay,
  }) async {
    await store.vault.ensureLoaded();
    final private = store.vault.isPrivate(book.id);
    final session = private ? store.vault.captureSession() : null;
    final label = bookLabel(forkName ?? source.name, 81);
    if (label.isEmpty ||
        label.length > 80 ||
        original == modified ||
        modified.trim().isEmpty) {
      throw const FormatException('请输入分支名称和修改后的正文');
    }
    _requireArchivedBodySize(original);
    _requireArchivedBodySize(modified);
    void check() {
      active();
      if (!_bookAllowed(book) || private != store.vault.isPrivate(book.id)) {
        throw const ContentBlocked();
      }
      if (session != null) store.vault.checkSession(session);
      _checkArchiveText(label);
      _checkArchiveText(original);
      _checkArchiveText(modified);
    }

    check();
    return store.db.atomic(() async {
      final work = await archivedWork(book, check);
      final fork = forkName != null;
      final (parent, chapter) = _archivedEditTarget(
        work,
        source,
        version,
        chapterId,
        fork ? label : null,
      );
      await verifyDisplay();
      _checkArchiveText('${parent.name} ${chapter.title} ${chapter.origin}');
      check();
      store.db.beforeCommit(check);
      final branch = await _writeArchivedRevision(
        book,
        work,
        parent,
        chapter,
        version,
        label,
        original,
        modified,
        check,
        fork: fork,
      );
      final primary = !fork && parent.name == work.name ? branch : work.primary;
      final missing = work.missingAt(parent, version);
      final updated = BookWorkArchive(
        title: work.title,
        author: work.author,
        origin: work.origin,
        name: primary.name,
        chapters: primary.chapters,
        history: primary.history,
        fork: primary.fork,
        archived: primary.archived,
        additionalBranches: List.unmodifiable([
          for (final item in work.additionalBranches)
            !fork && item.name == parent.name ? branch : item,
          if (fork) branch,
        ]),
        reading: work.reading,
        translations: work.translations,
        stageSummaries: work.stageSummaries,
        stageCheckpoints: work.stageCheckpoints,
        missingOriginals: {
          ...work.missingOriginals,
          if (missing.isNotEmpty) branch.history.last.id: missing,
        },
      );
      await _saveArchivedEdits(book, updated, check);
      return (work: updated, branch: branch);
    }, tables: {'app_meta'});
  }

  (ArchivedWorkBranch, ArchivedWorkChapter) _archivedEditTarget(
    BookWorkArchive work,
    ArchivedWorkBranch source,
    int version,
    String chapterId,
    String? forkName,
  ) {
    if (forkName != null &&
        (work.branches.length >= 200 ||
            work.branches.any((item) => item.name == forkName))) {
      throw const FormatException('分支名称已存在或已达到数量上限');
    }
    final parent = work.branches
        .where((item) => item.name == source.name)
        .firstOrNull;
    final chapter = source.chapters
        .where((item) => item.id == chapterId)
        .firstOrNull;
    if (parent == null ||
        chapter == null ||
        !parent.chapters.contains(chapter) ||
        version < 0 ||
        version >= 20000 ||
        version > source.history.length ||
        version > parent.history.length ||
        version > 0 &&
            source.history[version - 1].id != parent.history[version - 1].id) {
      throw const FormatException('恢复的分支版本已变化，请重新打开');
    }
    if (forkName == null &&
        (parent.archived || version != parent.history.length)) {
      throw const FormatException('请从该分支的最新可编辑版本继续，或另存分支');
    }
    return (parent, chapter);
  }

  Future<ArchivedWorkBranch> _writeArchivedRevision(
    Book book,
    BookWorkArchive work,
    ArchivedWorkBranch parent,
    ArchivedWorkChapter chapter,
    int version,
    String label,
    String original,
    String modified,
    void Function() check, {
    required bool fork,
  }) async {
    final history = parent.history.take(version).toList();
    final reference = history.lastOrNull?.id;
    final previous = BookWorkArchive.changesAt(parent, version)[chapter.id];
    final before = await _storeArchivedBody(book, work, original, check);
    final after = await _storeArchivedBody(book, work, modified, check);
    final revision = versionTextDigest(
      jsonEncode([book.id, label, reference, chapter.id, before, after]),
    );
    history.add((
      id: revision,
      chapter: chapter.id,
      chapterRevision: revision,
      sourceText: chapter.text,
      original: before,
      modified: after,
      notes: previous?.notes ?? const [],
      restoredFrom: null,
    ));
    return (
      name: label,
      chapters: parent.chapters,
      history: List<ArchivedWorkChange>.unmodifiable(history),
      fork: !fork
          ? parent.fork
          : reference == null
          ? null
          : (branch: parent.name, revision: reference),
      archived: false,
    );
  }

  Future<String> _storeArchivedBody(
    Book book,
    BookWorkArchive work,
    String body,
    void Function() check,
  ) async {
    final digest = versionTextDigest(body);
    if (work.chapters.any((item) => item.text == digest)) return digest;
    final key = _archiveTextKey(book, digest);
    final old = await store.readBookValue(book, key);
    check();
    if (old == null) {
      await store.writeBookValue(book, key, body);
    } else if (old != body) {
      throw const FormatException('作品包已有正文的摘要与内容不一致');
    }
    return digest;
  }

  Future<void> _saveArchivedEdits(
    Book book,
    BookWorkArchive work,
    void Function() check,
  ) async {
    final base = _archiveRecord(
      await store.readBookValue(book, _archiveKey(book)),
    );
    final manifest = work.toJson();
    final encoded = jsonEncode(manifest);
    if (utf8.encode(encoded).length > 16 * 1024 * 1024) {
      throw const FormatException('恢复分支的历史清单超过作品包大小限制');
    }
    BookWorkArchive.fromJson(manifest);
    check();
    await store.writeBookValue(book, _archiveEditsKey(book), {
      'base': base.digest,
      'digest': versionTextDigest(encoded),
      'manifest': manifest,
    });
  }

  void _requireArchivedBodySize(String text) {
    if (utf8.encode(text).length > BookResourceLimits.readingBytes) {
      throw const FormatException('此章正文超过离线阅读大小限制');
    }
  }
}

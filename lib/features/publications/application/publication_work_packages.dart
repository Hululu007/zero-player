part of 'publication_workflow.dart';

final class PublicationWorkPreview {
  const PublicationWorkPreview._(
    this._document,
    this._work,
    this._metadata,
    this._revision,
    this.alreadyInLibrary,
    this.archiveConflict,
  );
  final PublicationLocalDocument _document;
  final PublicationWorkFile _work;
  final PublicationWorkMetadata _metadata;
  final int _revision;
  final bool alreadyInLibrary;
  final bool archiveConflict;
  BookOriginal get original => _work.original;
  PublicationWorkArchive? get archive => _work.archive;
  PublicationEdition get edition => _metadata.edition;
  int get creativeCopies => _work.drafts.length;
  int get branches => _work.editions?.branches.length ?? 0;
  int get revisions => _work.editions?.revisions.length ?? 0;
}

extension PublicationWorkPackages on PublicationWorkflow {
  Future<String> importLocalWithArchive(
    PublicationLocalDocument document,
    PublicationZipEntry entry, {
    String? zipPassword,
    String? pdfPassword,
  }) => _usingWorkDocument(document, (owner, token) async {
    if (PublicationFormat.fromName(document.name) != PublicationFormat.zip) {
      throw const PublicationFailure(PublicationProblem.unsupported);
    }
    final revision = library.moduleRevision;
    final policy = bookSitePolicySnapshot(library.policy);
    void check() {
      token.check();
      library.requireEnabled(revision);
      library.requireImport('${document.name} ${entry.path}');
      if (bookSitePolicySnapshot(library.policy) != policy) {
        throw const PublicationFailure(PublicationProblem.blocked);
      }
    }

    check();
    final archive = document._owner == null
        ? await _copyToStage(
            document.file,
            PublicationFormat.zip,
            owner,
            token,
            allowEviction: false,
          )
        : document.file;
    final original = PublicationWorkArchive.fromSelection((
      name: document.name,
      bytes: await archive.length(),
      digest: await publicationFileDigest(archive, token),
    ), entry);
    check();
    final staged = await _extract(
      archive,
      entry,
      owner,
      token,
      zipPassword,
      allowEviction: false,
    );
    final digest = await publicationFileDigest(staged, token);
    final holding = publicationHoldingId(
      publicationLocalEditionId(digest),
      digest,
    );
    return library.workArchives.install(
      holding,
      owner,
      original,
      token,
      check,
      (commitArchive) => library.importStaged(
        staged,
        entry.path,
        entry.format,
        owner,
        token,
        originalName: entry.path,
        pdfPassword: pdfPassword,
        authorize: check,
        publishMetadata: (book, _) async {
          library.requireWorkAccess(book);
          if (book.uri.path != digest) {
            throw const FormatException('ZIP 成员摘要出现变化');
          }
          await commitArchive();
        },
      ),
      stagedArchive: archive,
    );
  });

  Future<void> exportRetainedWork(
    AcquisitionTask task,
    PublicationOutput output, {
    String? password,
  }) {
    final revision = library.moduleRevision;
    return _withArchive(task, (current) async {
      final evidence = current.archiveEvidence;
      if (current.candidate.format != PublicationFormat.zip ||
          evidence == null) {
        throw const FormatException('原 ZIP 缺少已登记的下载摘要');
      }
      library.requireEnabled(revision);
      library.requireImport(current.edition.title);
      final archive = transfer.part(current.id);
      if (!await archive.exists()) throw const FormatException('原 ZIP 缺失');
      final entries = {
        for (final entry in await PublicationZip.inspect(archive))
          publicationId('${current.edition.id}:${entry.path}'): entry,
      };
      final holding = (await library.holdings())
          .where(
            (item) =>
                item.digest == current.result &&
                entries.containsKey(item.edition.id),
          )
          .firstOrNull;
      if (holding == null || !holding.resident) {
        throw const FormatException('所选成员的本地副本待补齐');
      }
      final entry = entries[holding.edition.id]!;
      library.requireEnabled(revision);
      await output.exportWork(
        holding,
        password: password,
        retainedZip: (
          file: archive,
          reference: PublicationWorkArchive.fromSelection(evidence, entry),
        ),
      );
    });
  }

  Future<PublicationWorkPreview> previewWork(
    PublicationLocalDocument document,
    PublicationBackup backup,
  ) => _usingWorkDocument(document, (_, token) async {
    final revision = library.moduleRevision;
    void active() {
      token.check();
      library.requireEnabled(revision);
      library.requireImport(document.name);
    }

    final work = await PublicationWorkFile.read(document.file, token, active);
    final metadata = backup.decodeWork(work.backup, work.original);
    await library.legacy.vault.ensureLoaded();
    final book = _workBook(work, metadata);
    void check() {
      active();
      library.requireWorkAccess(book);
      library.requireImport(work.original.filename);
      _requireArchiveLabels(work.archive);
    }

    check();
    BookCreativeDrafts.requireSnapshotText(work.drafts, library.requireImport);
    await work.verifyContents(check, requireText: library.requireImport);
    final already = (await library.holdings()).any(
      (item) => item.id == metadata.holdingId,
    );
    final conflict = await library.workArchives.conflicts(
      metadata.holdingId,
      work.archive,
    );
    check();
    return PublicationWorkPreview._(
      document,
      work,
      metadata,
      revision,
      already,
      conflict,
    );
  });

  Future<String> restoreWork(
    PublicationWorkPreview preview,
    PublicationBackup backup, {
    String? pdfPassword,
    String? zipPassword,
  }) => _usingWorkDocument(preview._document, (owner, token) async {
    final original = preview.original;
    final book = _workBook(preview._work, preview._metadata);
    await library.legacy.vault.ensureLoaded();
    final policy = bookSitePolicySnapshot(library.policy);
    var revoked = false;
    void policyChanged() {
      if (policy != bookSitePolicySnapshot(library.policy)) revoked = true;
    }

    void vaultChanged() {
      if (library.legacy.vault.isPrivate(book.id)) revoked = true;
    }

    void check() {
      token.check();
      library.requireEnabled(preview._revision);
      if (revoked) throw const PublicationFailure(PublicationProblem.blocked);
      library.requireWorkAccess(book);
      library.requireImport(original.filename);
      _requireArchiveLabels(preview.archive);
    }

    library.policy.addListener(policyChanged);
    library.legacy.vault.addListener(vaultChanged);
    try {
      final document = preview._document;
      final work = await PublicationWorkFile.read(document.file, token, check);
      if (work.manifestDigest != preview._work.manifestDigest) {
        throw const FormatException('作品包已变化，请重新选择');
      }
      final sourceBytes = document._owner == null
          ? 0
          : await document.file.length();
      final stage = await _stageWorkOriginal(
        work,
        owner,
        sourceBytes,
        token,
        check,
        zipPassword: zipPassword,
      );
      Future<String> importBook(Future<void> Function()? commitArchive) =>
          library.importStaged(
            stage,
            original.filename,
            work.format,
            owner,
            token,
            edition: preview.edition,
            originalName: original.filename,
            pdfPassword: pdfPassword,
            authorize: check,
            exactFormat: true,
            publishMetadata: (book, sections) async {
              check();
              if (book.uri.path != original.digest) {
                throw const FormatException('作品包原件摘要出现变化');
              }
              await _restoreWorkDrafts(book, work);
              if (work.editions case final editions?) {
                editions.requireSections(sections);
                await library.restoreEditionHistory(book, editions);
              }
              await backup.restoreWork(preview._metadata, sections);
              await commitArchive?.call();
              check();
            },
          );
      if (work.archive case final archive?) {
        return await library.workArchives.install(
          preview._metadata.holdingId,
          owner,
          archive,
          token,
          check,
          importBook,
        );
      }
      return await importBook(null);
    } finally {
      library.policy.removeListener(policyChanged);
      library.legacy.vault.removeListener(vaultChanged);
    }
  });

  Future<File> _stageWorkOriginal(
    PublicationWorkFile work,
    String owner,
    int sourceBytes,
    CancellationToken token,
    void Function() check, {
    String? zipPassword,
  }) async {
    final bytes = sourceBytes + work.payloadBytes;
    await space.reserve(
      owner,
      bytes,
      used: sourceBytes,
      authorize: check,
      allowEviction: false,
    );
    final stage = File(
      p.join(space.taskDirectory(owner).path, 'book.${work.format.name}'),
    );
    await stage.parent.create(recursive: true);
    if (work.archive case final archive?) {
      final file = library.workArchives.stage(owner);
      await work.stageArchive(file, check);
      await work.verifyOriginal(check);
      final entry = (await PublicationZip.inspect(
        file,
      )).where((item) => item.path == archive.memberPath).firstOrNull;
      check();
      if (entry == null ||
          entry.encrypted != archive.encrypted ||
          entry.bytes != work.original.bytes ||
          !entry.format.accepts(work.format)) {
        throw const FormatException('原 ZIP 内的成员与作品清单不符');
      }
      await PublicationZip.extract(
        file,
        entry,
        stage,
        token,
        password: zipPassword,
      );
      check();
    } else {
      await work.stageOriginal(stage, check);
    }
    await space.checkpoint(owner, bytes);
    return stage;
  }

  void _requireArchiveLabels(PublicationWorkArchive? archive) {
    if (archive != null) {
      library.requireImport(
        '${archive.original.filename} ${archive.memberPath}',
      );
    }
  }

  Future<void> _restoreWorkDrafts(Book book, PublicationWorkFile work) async {
    BookCreativeDrafts.requireSnapshotText(work.drafts, library.requireImport);
    final key = BookCreativeDrafts.storageKey(book);
    final drafts = BookCreativeDrafts.mergeSnapshots(
      await library.legacy.readBookValue(book, key),
      work.drafts,
    );
    if (work.drafts.isNotEmpty) {
      await library.legacy.writeBookValue(book, key, drafts);
    }
  }

  Book _workBook(PublicationWorkFile work, PublicationWorkMetadata metadata) =>
      publicationReaderBook(
        work.original.digest,
        work.format,
        metadata.edition.title,
        metadata.edition.author,
      );

  Future<T> _usingWorkDocument<T>(
    PublicationLocalDocument document,
    Future<T> Function(String, CancellationToken) action,
  ) async {
    if (document._owner case final owner?) {
      final token = _imports[owner];
      if (token == null) throw const RequestCancelled();
      token.check();
      return action(owner, token);
    }
    return _withLocalImport(action);
  }
}

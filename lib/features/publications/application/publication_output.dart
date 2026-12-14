import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/protected_book_export.dart';
import '../../../core/platform/video_files.dart';
import '../../books/data/book_creative_drafts.dart';
import '../../books/data/book_offline_export.dart'
    show BookTextExportFormat, formatOfflineBookText;
import '../../books/data/kindle_text_revision.dart';
import '../../books/data/local_book.dart';
import '../../books/data/pdf_text_revision.dart';
import '../../books/data/rich_book.dart';
import '../../books/domain/rich_document_access.dart';
import '../../books/domain/book.dart' show bookLabel;
import '../../books/domain/book_original.dart';
import '../data/publication_documents.dart';
import '../data/publication_sources.dart';
import '../data/publication_transfer.dart';
import '../data/publication_work_archive.dart';
import '../data/publication_work_file.dart';
import '../domain/acquisition_task.dart';
import '../domain/publication.dart';
import '../domain/publication_library.dart';
import '../domain/publication_original_file.dart';
import 'publication_backup.dart';
import 'publication_library.dart';

final class PublicationOutput {
  PublicationOutput(this.library, this.backup, {ProtectedBookExport? exporter})
    : _exporter = exporter ?? ProtectedBookExport();
  final PublicationLibrary library;
  final PublicationBackup backup;
  final _tokens = <CancellationToken>{};
  final ProtectedBookExport _exporter;
  static const directoryPreference = 'automaticDirectory';

  Future<String?> pickDirectory() async {
    library.requireImport('');
    final path = await VideoFiles.chooseDirectory();
    library.requireImport('');
    if (path != null) {
      await library.store.setPreference(directoryPreference, path);
    }
    return path;
  }

  Future<void> clearDirectory() async {
    library.requireImport('');
    await library.store.setPreference(directoryPreference, '');
  }

  Future<void> exportBackup() => _withToken((token) async {
    final data = await backup.encode();
    await _exporter.saveBytes(
      '图书书库备份.json',
      utf8.encode(data),
      'application/json',
      cancellation: token,
      validate: () => library.requireImport(''),
    );
  });

  Future<void> exportWork(
    PublicationHolding holding, {
    String? password,
    PublicationWorkAttachment? retainedZip,
  }) => _withToken(
    (token) => library.workArchives.use(holding.id, (storedZip) async {
      final archive = retainedZip ?? storedZip;
      final ready = await library.open(holding, token, password: password);
      void check() {
        token.check();
        _requireOpen(ready);
        library.requireWorkAccess(ready.book);
        if (archive != null) {
          final info = archive.reference;
          library.requireImport('${info.original.filename} ${info.memberPath}');
        }
      }

      try {
        check();
        if (archive != null && !await archive.file.exists()) {
          throw const FormatException('原 ZIP 缺失，请先补齐原包');
        }
        final name =
            publicationOriginalFilename(
              archive?.reference.memberPath,
              holding.format,
            ) ??
            await library.originalFilename(holding, ready) ??
            publicationOriginalFilename(_name(holding), holding.format) ??
            '图书-${holding.digest.substring(0, 8)}.${holding.format.name}';
        final original = BookOriginal(
          filename: name,
          extension: p.extension(name),
          format: holding.format.name,
          digest: holding.digest,
          bytes: holding.bytes,
        );
        final (metadata, drafts, history) = await library.store.db.transaction(
          () async {
            final data = await backup.encodeWork(holding);
            final drafts = BookCreativeDrafts.validateSnapshot(
              await library.legacy.readBookValue(
                ready.book,
                BookCreativeDrafts.storageKey(ready.book),
              ),
            );
            final history = holding.format.supportsEditions
                ? await library.readEditionHistory(ready.book)
                : null;
            return (data, drafts, history);
          },
        );
        backup.decodeWork(
          metadata,
          original,
          sections: ready.admission.chapters.length,
        );
        BookCreativeDrafts.requireSnapshotText(drafts, library.requireImport);
        history?.requireAllowed(library.requireImport);
        history?.requireSections(ready.admission.chapters.length);
        check();
        final label = String.fromCharCodes(
          p.basenameWithoutExtension(name).runes.take(85),
        );
        await _exporter.saveGenerated(
          '$label.${PublicationWorkFile.extension}',
          'application/octet-stream',
          cancellation: token,
          validate: check,
          write: (target) => PublicationWorkFile.write(
            target: target,
            source: ready.file,
            original: original,
            backup: metadata,
            drafts: drafts,
            check: check,
            archive: archive,
            editions: history?.branches.isNotEmpty == true ? history : null,
          ),
        );
      } finally {
        await library.space.unlease(ready.lease);
      }
    }),
  );

  Future<void> exportStoredArchive(PublicationHolding holding) => _withToken(
    (token) => library.workArchives.use(holding.id, (archive) async {
      final revision = library.moduleRevision;
      await library.legacy.vault.ensureLoaded();
      if (archive == null) {
        throw const PublicationFailure(PublicationProblem.missing);
      }
      final info = archive.reference;
      final book = publicationReaderBook(
        holding.digest,
        holding.format,
        holding.edition.title,
        holding.edition.author,
      );
      void check() {
        token.check();
        library.requireEnabled(revision);
        library.requireWorkAccess(book);
        library.requireImport('${info.original.filename} ${info.memberPath}');
      }

      check();
      if (!await archive.file.exists()) {
        throw const FormatException('原 ZIP 缺失，请先补齐原包');
      }
      await verifyPublicationArchive(archive.file, info.evidence, token);
      await _exporter.saveFile(
        archive.file,
        info.original.filename,
        PublicationFormat.zip.mimeType,
        cancellation: token,
        validate: check,
        publication: (
          id: library.workArchives.owner(holding.id),
          legacy: false,
        ),
        identity: (bytes: info.original.bytes, digest: info.original.digest),
      );
    }),
  );

  Future<void> exportRule(PublicationSource source) =>
      _withToken((token) async {
        void validate() =>
            library.requireImport('${source.name} ${source.endpoint.host}');
        validate();
        if (!source.configurable) throw const FormatException('此书源没有可导出的规则');
        final raw = const JsonEncoder.withIndent('  ').convert(source.toSpec());
        await _exporter.saveBytes(
          '图书书源规则.json',
          utf8.encode(raw),
          'application/json',
          cancellation: token,
          validate: validate,
        );
      });

  Future<void> exportBook(PublicationHolding entry, {String? password}) =>
      _withToken((token) async {
        final ready = await library.open(entry, token, password: password);
        try {
          final original = await library.originalFilename(entry, ready);
          final format = original == null
              ? entry.format
              : PublicationFormat.fromName(original) ?? entry.format;
          await _exporter.saveFile(
            ready.file,
            original ?? _name(entry),
            entry.format.mimeType,
            cancellation: token,
            validate: () => _requireOpen(ready),
            publication: (
              id: p.basenameWithoutExtension(ready.file.path),
              legacy: p.equals(
                ready.file.parent.path,
                library.legacyDocuments.path,
              ),
            ),
            publicationTargetMime: format != entry.format
                ? format.mimeType
                : null,
          );
        } finally {
          await library.space.unlease(ready.lease);
        }
      });

  Future<void> exportArchive(
    AcquisitionTask task,
    File file,
    PublicationArchiveEvidence evidence,
  ) => _withToken((token) async {
    final revision = library.moduleRevision;
    final result = task.result;
    if (result == null) {
      throw const PublicationFailure(PublicationProblem.missing);
    }
    final member = publicationReaderBook(result, PublicationFormat.zip, '', '');
    if (await library.legacy.isPrivateBook(member.id)) {
      throw const PublicationFailure(PublicationProblem.blocked);
    }
    final visible =
        '${task.edition.title} ${task.edition.author} ${evidence.name ?? ''}';
    void check() {
      token.check();
      library.requireEnabled(revision);
      library.requireImport(visible);
      if (library.legacy.vault.isPrivate(member.id)) {
        throw const PublicationFailure(PublicationProblem.blocked);
      }
    }

    check();
    await verifyPublicationArchive(file, evidence, token);
    await _exporter.saveFile(
      file,
      evidence.name ?? '下载原包.zip',
      PublicationFormat.zip.mimeType,
      cancellation: token,
      validate: check,
      publication: (id: task.id, legacy: false),
      identity: (bytes: evidence.bytes, digest: evidence.digest),
    );
  });

  Future<void> exportTextRevision(
    PublicationHolding holding,
    PublicationOpened source,
    RichTextEdit edit,
    void Function() validate, {
    String Function(String)? canonicalText,
  }) => _withToken((token) async {
    void check() {
      token.check();
      validate();
      _requireOpen(source);
    }

    check();
    if (holding.format == PublicationFormat.zip ||
        source.book.uri.path != holding.digest) {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    final original =
        await library.originalFilename(holding, source) ?? _name(holding);
    final bytes = await readLocalBookBytes(source.file);
    check();
    if (bytes.length != holding.bytes ||
        sha256.convert(bytes).toString() != holding.digest) {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    final revised = await switch (holding.format) {
      PublicationFormat.pdf => writePdfTextRevision(bytes, edit, check),
      PublicationFormat.epub => writeEpubTextRevision(
        bytes: bytes,
        section: edit.section,
        displayed: edit.displayed,
        quote: edit.quote,
        start: edit.start,
        end: edit.end,
        replacement: edit.replacement,
        canonicalText:
            canonicalText ?? (throw const FormatException('缺少 EPUB 显示规则')),
        validateRevisedText: (changed) {
          check();
          library.requireImport(changed);
        },
      ),
      PublicationFormat.zip => throw const PublicationFailure(
        PublicationProblem.invalid,
      ),
      _ => writeKindleTextRevision(
        bytes: bytes,
        edit: edit,
        canonicalText:
            canonicalText ?? (throw const FormatException('缺少 Kindle 显示规则')),
      ),
    };
    check();
    if (revised.length > holding.format.maxBytes) {
      throw const FormatException('修改版超过原格式的文件大小限制');
    }
    if (holding.format != PublicationFormat.epub) {
      library.requireImport(
        edit.displayed.replaceRange(edit.start, edit.end, edit.replacement),
      );
    }
    final base = String.fromCharCodes(
      p.basenameWithoutExtension(original).runes.take(85),
    );
    await _exporter.saveBytes(
      '$base - 修改版${p.extension(original)}',
      revised,
      PublicationFormat.fromName(original)?.mimeType ?? holding.format.mimeType,
      cancellation: token,
      validate: check,
    );
  });

  Future<void> exportEdition(
    PublicationHolding holding,
    PublicationEditionSession session,
    String revision,
    String label,
    void Function() visible, {
    BookTextExportFormat? textFormat,
  }) => _withToken((token) async {
    void check() {
      token.check();
      visible();
      session.check();
      library.requireWorkAccess(session.book);
      library.requireImport(label);
    }

    check();
    if (!holding.format.supportsEditions ||
        holding.format != session.format ||
        session.book.uri.path != holding.digest) {
      throw const PublicationFailure(PublicationProblem.invalid);
    }
    final result = await session.build(
      revision,
      check,
      includeText: textFormat != null,
    );
    final original =
        await library.originalFilename(holding, session.document) ??
        _name(holding);
    final base = bookLabel(
      '${p.basenameWithoutExtension(original)} - $label',
      110,
    ).replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    if (textFormat != null) {
      final text = formatOfflineBookText(
        session.book,
        result.textSections!,
        textFormat,
      );
      await _exporter.saveText(
        '$base.${textFormat.extension}',
        text,
        mime: textFormat.mime,
        cancellation: token,
        validate: check,
      );
      return;
    }
    await _exporter.saveBytes(
      '$base${p.extension(original)}',
      result.bytes,
      PublicationFormat.fromName(original)?.mimeType ?? holding.format.mimeType,
      cancellation: token,
      validate: check,
    );
  });

  Future<String?> autoSave(String digest, {String? password}) async {
    final destination = await library.store.preference(directoryPreference);
    if (destination == null || destination.isEmpty) return null;
    final holding = (await library.holdings())
        .where((entry) => entry.digest == digest && entry.resident)
        .firstOrNull;
    if (holding == null) return null;
    return _withToken((token) async {
      final ready = await library.open(holding, token, password: password);
      final name = _name(holding, suffix: '-${digest.substring(0, 8)}');
      try {
        _requireOpen(ready);
        final existing = await VideoFiles.recoverSave(
          destination,
          name,
          digest,
          publication: true,
        );
        _requireOpen(ready);
        token.check();
        return existing ??
            await VideoFiles.save(
              ready.file,
              destination,
              name,
              cancellation: token,
              publicationMime: holding.format.mimeType,
            );
      } on PlatformException catch (error) {
        throw PublicationFailure(switch (error.code) {
          'publication_directory_permission' =>
            PublicationProblem.directoryPermission,
          'publication_directory_unavailable' =>
            PublicationProblem.directoryUnavailable,
          'publication_destination_conflict' =>
            PublicationProblem.destinationConflict,
          'publication_disk_full' => PublicationProblem.diskFull,
          _ => PublicationProblem.storage,
        });
      } on FileSystemException catch (error) {
        throw PublicationFailure(
          await _desktopSaveProblem(error, destination, name),
        );
      } finally {
        await library.space.unlease(ready.lease);
      }
    });
  }

  Future<PublicationProblem> _desktopSaveProblem(
    FileSystemException error,
    String destination,
    String name,
  ) async {
    if (Platform.isWindows) {
      switch (error.osError?.errorCode) {
        case 5: // ERROR_ACCESS_DENIED
          return PublicationProblem.directoryPermission;
        case 39 || 112: // ERROR_HANDLE_DISK_FULL or ERROR_DISK_FULL
          return PublicationProblem.diskFull;
        case 80 || 183: // ERROR_FILE_EXISTS or ERROR_ALREADY_EXISTS
          return PublicationProblem.destinationConflict;
      }
    }
    final target = await FileSystemEntity.type(
      p.join(destination, name),
      followLinks: false,
    );
    if (target != FileSystemEntityType.notFound) {
      return PublicationProblem.destinationConflict;
    }
    return await Directory(destination).exists()
        ? PublicationProblem.storage
        : PublicationProblem.directoryUnavailable;
  }

  Future<T> _withToken<T>(Future<T> Function(CancellationToken) action) async {
    library.requireImport('');
    final token = CancellationToken();
    _tokens.add(token);
    try {
      return await action(token);
    } finally {
      _tokens.remove(token);
    }
  }

  void revoke() {
    for (final token in _tokens) {
      token.cancel();
    }
  }

  void _requireOpen(PublicationOpened book) {
    library.requireImport(book.book.title);
    if (!book.allowed()) {
      throw const PublicationFailure(PublicationProblem.blocked);
    }
  }

  String _name(PublicationHolding item, {String suffix = ''}) {
    final title = publicationLabel(item.edition.title, max: 80)
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceFirst(RegExp(r'[. ]+$'), '');
    return '${title.isEmpty ? '图书' : title}$suffix.${item.format.name}';
  }
}

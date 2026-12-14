import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../../../core/network/cancellation_token.dart';
import '../../books/data/book_creative_drafts.dart';
import '../../books/data/book_work_file_header.dart';
import '../../books/data/kindle_text_revision.dart';
import '../../books/data/local_book.dart';
import '../../books/data/pdf_text_revision.dart';
import '../../books/data/rich_book.dart';
import '../../books/domain/book_original.dart';
import '../../books/domain/rich_work_history.dart';
import '../domain/publication.dart';
import '../domain/publication_original_file.dart';
import 'publication_work_archive.dart';

/// A publication package stores the book and optional ZIP as byte streams.
/// Book names and metadata never determine a staging path.
final class PublicationWorkFile {
  const PublicationWorkFile._(
    this.file,
    this.original,
    this.format,
    this.backup,
    this.drafts,
    this.editions,
    this.archive,
    this.manifestDigest,
    this._offset,
  );

  final File file;
  final BookOriginal original;
  final PublicationFormat format;
  final Map<String, Object?> backup, drafts;
  final RichWorkHistory? editions;
  final PublicationWorkArchive? archive;
  final String manifestDigest;
  final int _offset;
  int get payloadBytes => original.bytes + (archive?.original.bytes ?? 0);
  int get _archiveOffset => _offset + original.bytes;

  static const extension = BookWorkFileHeader.extension;
  static const _version = 3;
  static const _editionVersion = 11;
  static const _manifestLimit = 8 << 20;
  static final maxBytes =
      PublicationFormat.pdf.maxBytes +
      PublicationFormat.zip.maxBytes +
      _manifestLimit +
      BookWorkFileHeader.length;
  static const _invalid = FormatException('出版作品包的原件格式或摘要不符');

  static bool hasExtension(String name) =>
      p.extension(name).toLowerCase() == '.$extension';

  static Future<PublicationWorkFile> read(
    File file,
    CancellationToken token,
    void Function() check,
  ) async {
    check();
    final handle = await file.open();
    try {
      final header = await BookWorkFileHeader.read(
        handle,
        const {_version, _editionVersion},
        token,
        maxBytes: _manifestLimit,
      );
      final manifest = jsonDecode(utf8.decode(header.bytes));
      if (manifest is! Map<String, Object?> ||
          manifest['backup'] is! Map<String, Object?>) {
        throw const FormatException('出版作品清单无效');
      }
      final original = BookOriginal.fromJson(manifest['original']);
      final format = _format(original);
      final drafts = BookCreativeDrafts.validateSnapshot(manifest['drafts']);
      final editions = _readEditions(
        manifest['editions'],
        header.version,
        original,
        format,
      );
      final archive = manifest['archive'] == null
          ? null
          : PublicationWorkArchive.fromJson(manifest['archive']);
      archive?.requireMember(original, format);
      final length = original.bytes + (archive?.original.bytes ?? 0);
      if (await handle.length() != header.payloadOffset + length) {
        throw _invalid;
      }
      check();
      return PublicationWorkFile._(
        file,
        original,
        format,
        Map<String, Object?>.unmodifiable(
          manifest['backup'] as Map<String, Object?>,
        ),
        Map<String, Object?>.unmodifiable(drafts),
        editions,
        archive,
        header.digest,
        header.payloadOffset,
      );
    } finally {
      await handle.close();
    }
  }

  static Future<void> write({
    required File target,
    required File source,
    required BookOriginal original,
    required Map<String, Object?> backup,
    required Map<String, Object?> drafts,
    required void Function() check,
    PublicationWorkAttachment? archive,
    RichWorkHistory? editions,
  }) async {
    final format = _format(original);
    archive?.reference.requireMember(original, format);
    final version = editions == null ? _version : _editionVersion;
    _readEditions(editions?.toJson(), version, original, format);
    final manifest = utf8.encode(
      jsonEncode({
        'original': original.toJson(),
        'backup': backup,
        'drafts': BookCreativeDrafts.validateSnapshot(drafts),
        if (editions != null) 'editions': editions.toJson(),
        if (archive != null) 'archive': archive.reference.toJson(),
      }),
    );
    final header = BookWorkFileHeader.encode(
      version,
      manifest,
      maxBytes: _manifestLimit,
    );
    check();
    final out = await target.open(mode: FileMode.writeOnly);
    try {
      await out.writeFrom(header);
      await out.writeFrom(manifest);
      await _verify(source.openRead(), original, check, out);
      if (archive != null) {
        await _verify(
          archive.file.openRead(),
          archive.reference.original,
          check,
          out,
        );
      }
      await out.flush();
      check();
    } finally {
      await out.close();
    }
  }

  Future<void> verifyContents(
    void Function() check, {
    void Function(String)? requireText,
  }) async {
    if (editions case final history?) {
      history.requireAllowed(requireText ?? (_) => check());
      final buffer = BytesBuilder(copy: false);
      await _verify(
        file.openRead(_offset, _archiveOffset),
        original,
        check,
        null,
        retain: buffer.add,
      );
      final patches = [
        for (final version in history.revisions.values) ?version.patch,
      ];
      final bytes = buffer.takeBytes();
      final count = await switch (format) {
        PublicationFormat.pdf => verifyPdfEditionPatches(bytes, patches, check),
        PublicationFormat.epub => verifyEpubEditionPatches(bytes, patches),
        _ => verifyKindleEditionPatches(bytes, patches),
      };
      check();
      history.requireSections(count);
    } else {
      await verifyOriginal(check);
    }
    if (archive case final item?) {
      await _verify(file.openRead(_archiveOffset), item.original, check, null);
    }
  }

  Future<void> verifyOriginal(void Function() check) =>
      _verify(file.openRead(_offset, _archiveOffset), original, check, null);

  Future<void> stageOriginal(File destination, void Function() check) => _stage(
    destination,
    check,
    file.openRead(_offset, _archiveOffset),
    original,
  );

  Future<void> stageArchive(File destination, void Function() check) => _stage(
    destination,
    check,
    file.openRead(_archiveOffset),
    archive!.original,
  );

  static Future<void> _stage(
    File destination,
    void Function() check,
    Stream<List<int>> source,
    BookOriginal identity,
  ) async {
    check();
    final out = await destination.open(mode: FileMode.writeOnly);
    try {
      await _verify(source, identity, check, out);
      await out.flush();
      check();
    } finally {
      await out.close();
    }
  }

  static PublicationFormat _format(BookOriginal original) {
    final format = PublicationFormat.fromName('document.${original.format}');
    if (format == null ||
        format == PublicationFormat.zip ||
        format == PublicationFormat.azw ||
        original.bytes > format.maxBytes ||
        publicationOriginalFilename(original.filename, format) !=
            original.filename ||
        p.extension(original.filename) != original.extension) {
      throw _invalid;
    }
    return format;
  }

  static RichWorkHistory? _readEditions(
    Object? raw,
    int version,
    BookOriginal original,
    PublicationFormat format,
  ) {
    if (raw == null && version == _version) return null;
    if (raw == null ||
        version != _editionVersion ||
        !format.supportsEditions ||
        original.bytes > maxLocalBookBytes) {
      throw const FormatException('出版作品包的分支格式无效');
    }
    final history = RichWorkHistory.fromJson(raw, original.digest);
    if (history.branches.isEmpty) {
      throw const FormatException('出版作品包缺少分支');
    }
    return history;
  }

  static Future<void> _verify(
    Stream<List<int>> input,
    BookOriginal identity,
    void Function() check,
    RandomAccessFile? target, {
    void Function(List<int>)? retain,
  }) async {
    check();
    var bytes = 0;
    Stream<List<int>> checkedChunks() async* {
      await for (final chunk in input) {
        check();
        bytes += chunk.length;
        if (bytes > identity.bytes) throw _invalid;
        if (target != null) await target.writeFrom(chunk);
        retain?.call(chunk);
        yield chunk;
      }
    }

    final digest = await sha256.bind(checkedChunks()).single;
    check();
    if (bytes != identity.bytes || digest.toString() != identity.digest) {
      throw _invalid;
    }
  }
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/network/cancellation_token.dart';
import '../domain/book_original.dart';
import '../domain/book_story_entry.dart';
import '../domain/book_work_archive.dart';
import 'book_resource_limits.dart';
import 'book_work_file_header.dart';
import 'local_book.dart';

const _singleBranchVersion = 2;
const _multiBranchVersion = 4;
const _editionMetadataVersion = 5;
const _editionMarksVersion = 6;
const _adoptedTranslationsVersion = 7;
const _translationRevisionsVersion = 8;
const _translationOriginsVersion = 9;
const _originalFileVersion = 10;
const _draftStoryVersion = 12;
const _stageOutlineVersion = 13;
const _stageSummaryVersion = 14;
const _stageCheckpointVersion = 15;
const _stageInputsVersion = 16;
const _stageFactsVersion = 17;
const _stageLinksVersion = 18;
const _archiveVersions = {
  _singleBranchVersion,
  _multiBranchVersion,
  _editionMetadataVersion,
  _editionMarksVersion,
  _adoptedTranslationsVersion,
  _translationRevisionsVersion,
  _translationOriginsVersion,
  _originalFileVersion,
  _draftStoryVersion,
  _stageOutlineVersion,
  _stageSummaryVersion,
  _stageCheckpointVersion,
  _stageInputsVersion,
  _stageFactsVersion,
  _stageLinksVersion,
};
const _manifestLimit = 16 * 1024 * 1024;
const _archiveLimit = BookResourceLimits.offlineTextBytes;
const _invalidArchive = FormatException('作品包缺少正文或摘要校验失败');
const _invalidOriginal = FormatException('作品包的 TXT 原件长度或摘要不符');
const _originalPiece = 64 * 1024;

int _formatVersion(BookWorkArchive work, BookOriginal? original) {
  final local = work.origin == BookWorkArchive.localTextOrigin;
  if (local != (original != null)) throw _invalidArchive;
  if (!local &&
      work.branches.any(
        (branch) => branch.chapters.any(
          (chapter) => chapter.origin == BookWorkArchive.localTextOrigin,
        ),
      )) {
    throw _invalidArchive;
  }
  final stages = work.stageCheckpoints.values;
  if (stages.any((stage) => stage.links != null)) return _stageLinksVersion;
  if (stages.any((stage) => stage.inputs?.facts.isNotEmpty == true)) {
    return _stageFactsVersion;
  }
  if (stages.any((stage) => stage.inputs != null)) {
    return _stageInputsVersion;
  }
  if (work.stageCheckpoints.isNotEmpty) return _stageCheckpointVersion;
  if (work.stageSummaries.isNotEmpty) return _stageSummaryVersion;
  final notes = work.branches
      .expand((branch) => branch.history)
      .expand((change) => change.notes);
  if (notes.any(
    (note) =>
        note.kind == BookStoryEntryKind.outline && note.activeChapters != null,
  )) {
    return _stageOutlineVersion;
  }
  if (notes.any(
    (note) => note.draftEvidence != null || note.retiredFrom != null,
  )) {
    return _draftStoryVersion;
  }
  if (local) return _originalFileVersion;
  if (work.translations.any((item) => item.hasOrigins)) {
    return _translationOriginsVersion;
  }
  if (work.translations.any((item) => item.hasRevisions)) {
    return _translationRevisionsVersion;
  }
  if (work.translations.isNotEmpty) return _adoptedTranslationsVersion;
  if (work.reading.any((edition) => edition.marks.isNotEmpty)) {
    return _editionMarksVersion;
  }
  if (work.reading.isNotEmpty || work.missingOriginals.isNotEmpty) {
    return _editionMetadataVersion;
  }
  return work.additionalBranches.isEmpty
      ? _singleBranchVersion
      : _multiBranchVersion;
}

typedef _BlockRange = ({int start, int bytes});
typedef _OriginalRange = ({BookOriginal identity, int start});
typedef BookArchiveOriginal = ({BookOriginal identity, Uint8List bytes});

void _checkOriginalIdentity(BookOriginal identity) {
  if (identity.format != 'txt' ||
      identity.extension.toLowerCase() != '.txt' ||
      identity.bytes > maxLocalBookBytes) {
    throw _invalidOriginal;
  }
}

final class BookWorkArchiveReader {
  const BookWorkArchiveReader._(
    this.work,
    this.digest,
    this._file,
    this._ranges,
    this._original,
    this._token,
  );

  final BookWorkArchive work;
  final String digest;
  final RandomAccessFile _file;
  final Map<String, _BlockRange> _ranges;
  final _OriginalRange? _original;
  final CancellationToken _token;

  static const maxFileBytes =
      BookWorkFileHeader.length +
      _manifestLimit +
      _archiveLimit +
      maxLocalBookBytes;

  Iterable<String> get references => _ranges.keys;
  BookOriginal? get original => _original?.identity;

  static Future<bool> recognizes(File file, CancellationToken token) =>
      BookWorkFileHeader.recognizes(file, _archiveVersions, token);

  static Future<T> open<T>(
    File file,
    CancellationToken token,
    Future<T> Function(BookWorkArchiveReader) read,
  ) async {
    token.check();
    final input = await file.open();
    try {
      final (work, digest, ranges, original) = await _readManifest(
        input,
        token,
      );
      return await read(
        BookWorkArchiveReader._(work, digest, input, ranges, original, token),
      );
    } finally {
      await input.close();
    }
  }

  static Future<
    (BookWorkArchive, String, Map<String, _BlockRange>, _OriginalRange?)
  >
  _readManifest(RandomAccessFile input, CancellationToken token) async {
    final header = await BookWorkFileHeader.read(
      input,
      _archiveVersions,
      token,
      maxBytes: _manifestLimit,
    );
    final manifest = jsonDecode(utf8.decode(header.bytes));
    if (manifest is! Map || manifest['blocks'] is! List) throw _invalidArchive;
    final work = BookWorkArchive.fromJson(manifest['work']);
    final original = manifest['original'] == null
        ? null
        : BookOriginal.fromJson(manifest['original']);
    if (original != null) _checkOriginalIdentity(original);
    if (header.version != _formatVersion(work, original)) {
      throw _invalidArchive;
    }
    final ranges = _readRanges(
      manifest['blocks'] as List,
      work.textReferences,
      header.payloadOffset,
    );
    final last = ranges.values.lastOrNull;
    if (last == null) throw _invalidArchive;
    final end = last.start + last.bytes;
    if (await input.length() != end + (original?.bytes ?? 0)) {
      throw _invalidArchive;
    }
    token.check();
    return (
      work,
      header.digest,
      ranges,
      original == null ? null : (identity: original, start: end),
    );
  }

  static Map<String, _BlockRange> _readRanges(
    List blocks,
    Set<String> references,
    int payloadOffset,
  ) {
    if (blocks.length != references.length) throw _invalidArchive;
    var offset = payloadOffset;
    final ranges = <String, _BlockRange>{};
    for (final row in blocks) {
      if (row case [final String digest, final int bytes]
          when references.remove(digest) &&
              bytes > 0 &&
              bytes <= BookResourceLimits.readingBytes) {
        ranges[digest] = (start: offset, bytes: bytes);
        offset += bytes;
        if (offset > _archiveLimit + payloadOffset) {
          throw _invalidArchive;
        }
      } else {
        throw _invalidArchive;
      }
    }
    return ranges;
  }

  Future<String> text(String digest) async {
    final range = _ranges[digest];
    if (range == null) throw _invalidArchive;
    _token.check();
    await _file.setPosition(range.start);
    final bytes = await _file.read(range.bytes);
    if (bytes.length != range.bytes ||
        sha256.convert(bytes).toString() != digest) {
      throw _invalidArchive;
    }
    _token.check();
    return utf8.decode(bytes);
  }

  Future<BookArchiveOriginal?> originalFile() async {
    final range = _original;
    if (range == null) return null;
    final identity = range.identity;
    final bytes = Uint8List(identity.bytes);
    _token.check();
    await _file.setPosition(range.start);
    for (var offset = 0; offset < bytes.length; offset += _originalPiece) {
      _token.check();
      final end = (offset + _originalPiece).clamp(0, bytes.length);
      if (await _file.readInto(bytes, offset, end) != end - offset) {
        throw _invalidOriginal;
      }
    }
    if (sha256.convert(bytes).toString() != identity.digest) {
      throw _invalidOriginal;
    }
    _token.check();
    return (identity: identity, bytes: bytes);
  }
}

final class BookWorkArchiveWriter {
  BookWorkArchiveWriter._(this._payload, this._check);
  final RandomAccessFile _payload;
  final void Function() _check;
  final _blocks = <String, int>{};
  var _bytes = 0;

  static Future<void> write(
    File stage,
    void Function() check,
    Future<BookWorkArchive> Function(BookWorkArchiveWriter) assemble, {
    BookArchiveOriginal? original,
  }) async {
    final temporary = await stage.parent.createTemp('work-payload-');
    try {
      final payload = File('${temporary.path}${Platform.pathSeparator}blocks');
      final output = await payload.open(mode: FileMode.writeOnly);
      final writer = BookWorkArchiveWriter._(output, check);
      final BookWorkArchive work;
      try {
        work = await assemble(writer);
        check();
        await output.flush();
      } finally {
        await output.close();
      }
      await writer._publish(stage, payload, work, original);
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  Future<String> store(String text) async {
    _check();
    final bytes = utf8.encode(text);
    if (bytes.isEmpty || bytes.length > BookResourceLimits.readingBytes) {
      throw _invalidArchive;
    }
    final digest = sha256.convert(bytes).toString();
    if (_blocks.containsKey(digest)) return digest;
    if (_bytes + bytes.length > _archiveLimit) {
      throw const FormatException('网文作品包超过离线正文大小上限');
    }
    await _payload.writeFrom(bytes);
    _blocks[digest] = bytes.length;
    _bytes += bytes.length;
    return digest;
  }

  Future<void> _publish(
    File stage,
    File payload,
    BookWorkArchive work,
    BookArchiveOriginal? original,
  ) async {
    final data = work.toJson();
    final expected = work.textReferences;
    if (_blocks.length != expected.length ||
        !_blocks.keys.every(expected.contains)) {
      throw _invalidArchive;
    }
    final manifest = utf8.encode(
      jsonEncode({
        'work': data,
        'blocks': [
          for (final item in _blocks.entries) [item.key, item.value],
        ],
        if (original != null) 'original': original.identity.toJson(),
      }),
    );
    BookWorkArchive.fromJson(data);
    if (original != null) {
      _checkOriginalIdentity(BookOriginal.fromJson(original.identity.toJson()));
      if (original.bytes.length != original.identity.bytes ||
          sha256.convert(original.bytes).toString() !=
              original.identity.digest) {
        throw _invalidOriginal;
      }
    }
    final header = BookWorkFileHeader.encode(
      _formatVersion(work, original?.identity),
      manifest,
      maxBytes: _manifestLimit,
    );
    _check();
    final out = await stage.open(mode: FileMode.writeOnly);
    try {
      await out.writeFrom(header);
      await out.writeFrom(manifest);
      await for (final piece in payload.openRead()) {
        _check();
        await out.writeFrom(piece);
      }
      if (original != null) {
        final bytes = original.bytes;
        for (var offset = 0; offset < bytes.length; offset += _originalPiece) {
          _check();
          await out.writeFrom(
            bytes,
            offset,
            (offset + _originalPiece).clamp(0, bytes.length),
          );
        }
      }
      await out.flush();
      _check();
    } finally {
      await out.close();
    }
  }
}

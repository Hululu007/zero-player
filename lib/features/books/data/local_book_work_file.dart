import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../../core/network/cancellation_token.dart';
import '../domain/book_original.dart';
import 'book_creative_drafts.dart';
import 'book_work_file_header.dart';
import 'local_book.dart';

typedef BookWorkPosition = ({String chapter, double fraction, int? offset});

/// Versioned framing for one original and a bounded UTF-8 manifest.
/// No package field is used as a filesystem path during restore.
final class LocalBookWorkFile {
  const LocalBookWorkFile(
    this.original,
    this.bytes,
    this.drafts,
    this.position,
  );

  final BookOriginal original;
  final Uint8List bytes;
  final Map<String, Object?> drafts;
  final BookWorkPosition? position;
  static const extension = BookWorkFileHeader.extension;
  static const _version = 1;
  static const _maxManifest = 8 * 1024 * 1024;
  static const _piece = 64 * 1024;

  Future<void> write(File file, void Function() check) async {
    _checkOriginal(original, bytes);
    final manifest = utf8.encode(
      jsonEncode({
        'original': original.toJson(),
        'drafts': BookCreativeDrafts.validateSnapshot(drafts),
        if (position case final value?)
          'position': {
            'chapter': value.chapter,
            'fraction': value.fraction,
            'offset': value.offset,
          },
      }),
    );
    final header = BookWorkFileHeader.encode(
      _version,
      manifest,
      maxBytes: _maxManifest,
    );
    check();
    final output = await file.open(mode: FileMode.writeOnly);
    try {
      await output.writeFrom(header);
      await output.writeFrom(manifest);
      for (var offset = 0; offset < bytes.length; offset += _piece) {
        check();
        await output.writeFrom(
          bytes,
          offset,
          (offset + _piece).clamp(0, bytes.length),
        );
      }
      check();
      await output.flush();
    } finally {
      await output.close();
    }
    check();
  }

  static Future<LocalBookWorkFile> read(
    File file,
    CancellationToken token,
  ) async {
    token.check();
    final input = await file.open();
    try {
      final manifest = await BookWorkFileHeader.read(
        input,
        const {_version},
        token,
        maxBytes: _maxManifest,
      );
      final raw = jsonDecode(utf8.decode(manifest.bytes));
      if (raw is! Map) throw const FormatException('作品清单无效');
      final original = BookOriginal.fromJson(raw['original']);
      if (original.bytes > maxLocalBookBytes ||
          await input.length() != manifest.payloadOffset + original.bytes) {
        throw const FormatException('作品包的原文件长度不符');
      }
      final drafts = BookCreativeDrafts.validateSnapshot(raw['drafts']);
      final position = _readPosition(raw['position']);
      final bytes = Uint8List(original.bytes);
      for (var offset = 0; offset < bytes.length; offset += _piece) {
        token.check();
        final end = (offset + _piece).clamp(0, bytes.length);
        if (await input.readInto(bytes, offset, end) != end - offset) {
          throw const FormatException('作品包的原文件不完整');
        }
      }
      _checkOriginal(original, bytes);
      token.check();
      return LocalBookWorkFile(original, bytes, drafts, position);
    } finally {
      await input.close();
    }
  }

  static void _checkOriginal(BookOriginal original, Uint8List bytes) {
    if (!const {'txt', 'epub', 'pdf'}.contains(original.format) ||
        original.extension.toLowerCase() != '.${original.format}' ||
        bytes.length != original.bytes ||
        bytes.length > maxLocalBookBytes ||
        sha256.convert(bytes).toString() != original.digest) {
      throw const FormatException('作品包的原文件格式或摘要不符');
    }
  }

  static BookWorkPosition? _readPosition(Object? raw) {
    if (raw == null) return null;
    if (raw
        case {
          'chapter': final String chapter,
          'fraction': final num fraction,
          'offset': final int? offset,
        }
        when chapter.isNotEmpty &&
            chapter.length <= 160 &&
            fraction.isFinite &&
            fraction >= 0 &&
            fraction <= 1 &&
            (offset == null || offset >= 0 && offset <= maxLocalBookBytes)) {
      return (chapter: chapter, fraction: fraction.toDouble(), offset: offset);
    }
    throw const FormatException('作品包阅读位置无效');
  }
}

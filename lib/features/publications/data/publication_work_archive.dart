import 'dart:io';

import 'package:path/path.dart' as p;

import '../../books/domain/book_original.dart';
import '../domain/publication.dart';
import '../domain/publication_original_file.dart';
import 'publication_zip.dart';

typedef PublicationWorkAttachment = ({
  File file,
  PublicationWorkArchive reference,
});

/// Identifies the ZIP container and the exact member associated with a holding.
final class PublicationWorkArchive {
  const PublicationWorkArchive._(
    this.original,
    this.memberPath,
    this.encrypted,
  );

  final BookOriginal original;
  final String memberPath;
  final bool encrypted;

  static PublicationWorkArchive fromSelection(
    PublicationArchiveEvidence evidence,
    PublicationZipEntry entry,
  ) {
    if (!isPublicationDigest(evidence.digest)) {
      throw const FormatException('ZIP 原包缺少有效摘要');
    }
    final name =
        publicationOriginalFilename(evidence.name, PublicationFormat.zip) ??
        '原包-${evidence.digest.substring(0, 8)}.zip';
    return PublicationWorkArchive.fromJson({
      'original': BookOriginal(
        filename: name,
        extension: p.extension(name),
        format: 'zip',
        digest: evidence.digest,
        bytes: evidence.bytes,
      ).toJson(),
      'member': entry.path,
      'encrypted': entry.encrypted,
    });
  }

  factory PublicationWorkArchive.fromJson(Object? raw) {
    if (raw is! Map || raw['member'] is! String || raw['encrypted'] is! bool) {
      throw const FormatException('作品包的 ZIP 成员记录无效');
    }
    final original = BookOriginal.fromJson(raw['original']);
    final path = raw['member'] as String;
    final format = PublicationFormat.fromName(path);
    if (original.format != 'zip' ||
        original.bytes > PublicationFormat.zip.maxBytes ||
        publicationOriginalFilename(original.filename, PublicationFormat.zip) !=
            original.filename ||
        !isPublicationZipPath(path) ||
        format == null ||
        format == PublicationFormat.zip ||
        publicationOriginalFilename(path, format) == null) {
      throw const FormatException('作品包的 ZIP 原件或成员格式无效');
    }
    return PublicationWorkArchive._(original, path, raw['encrypted'] as bool);
  }

  void requireMember(BookOriginal book, PublicationFormat format) {
    if (publicationOriginalFilename(memberPath, format) != book.filename ||
        original.digest == book.digest) {
      throw const FormatException('作品包的 ZIP 成员与图书原件不符');
    }
  }

  PublicationArchiveEvidence get evidence =>
      (name: original.filename, digest: original.digest, bytes: original.bytes);

  Map<String, Object> toJson() => {
    'original': original.toJson(),
    'member': memberPath,
    'encrypted': encrypted,
  };
}

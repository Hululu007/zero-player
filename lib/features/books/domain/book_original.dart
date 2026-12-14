/// Source identity is separate from the managed filename and reading format.
/// In particular AZW may contain MOBI bytes, and a ZIP is not its selected book.
final class BookOriginal {
  const BookOriginal({
    required this.filename,
    required this.extension,
    required this.format,
    required this.digest,
    required this.bytes,
  });

  final String filename, extension, format, digest;
  final int bytes;

  Map<String, Object> toJson() => {
    'version': 1,
    'filename': filename,
    'extension': extension,
    'format': format,
    'sha256': digest,
    'bytes': bytes,
  };

  factory BookOriginal.fromJson(Object? raw) {
    if (raw is! Map ||
        raw['version'] != 1 ||
        raw['filename'] is! String ||
        (raw['filename'] as String).isEmpty ||
        (raw['filename'] as String).length > 255 ||
        (raw['filename'] as String).contains(
          RegExp(r'[/\\:*?"<>|\x00-\x1f]'),
        ) ||
        raw['extension'] is! String ||
        !RegExp(r'^\.[A-Za-z0-9]+$').hasMatch(raw['extension'] as String) ||
        !(raw['filename'] as String).endsWith(raw['extension'] as String) ||
        raw['format'] is! String ||
        !const {
          'txt',
          'epub',
          'pdf',
          'mobi',
          'azw3',
          'zip',
        }.contains(raw['format']) ||
        raw['sha256'] is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(raw['sha256'] as String) ||
        raw['bytes'] is! int ||
        (raw['bytes'] as int) <= 0) {
      throw const FormatException('原件来源记录损坏');
    }
    return BookOriginal(
      filename: raw['filename'] as String,
      extension: raw['extension'] as String,
      format: raw['format'] as String,
      digest: raw['sha256'] as String,
      bytes: raw['bytes'] as int,
    );
  }
}

enum BookOriginalState { available, missing, unregistered, corrupt, locked }

/// A missing legacy original must never be reconstructed from parsed chapters.
typedef BookOriginalStatus = ({
  BookOriginalState state,
  BookOriginal? original,
});

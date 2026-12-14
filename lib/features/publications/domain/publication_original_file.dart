import 'package:path/path.dart' as p;

import 'publication.dart';

typedef PublicationArchiveEvidence = ({String digest, int bytes, String? name});

String? publicationOriginalFilename(
  String? original,
  PublicationFormat format,
) {
  if (original == null) return null;
  final name = p.windows.basename(p.posix.basename(original));
  if (name.length > 240 ||
      RegExp(r'[\\/:*?"<>|\x00-\x1f\x7f]').hasMatch(name) ||
      RegExp(
        r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]) *(\.|$)',
        caseSensitive: false,
      ).hasMatch(name) ||
      PublicationFormat.fromName(name)?.accepts(format) != true) {
    return null;
  }
  return name;
}

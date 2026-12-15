import 'package:path/path.dart' as p;

import '../domain/publication.dart';

/// Unknown file types can still be saved and located in Explorer.
bool canOpenCloudFile(String path) => const {
  '.txt',
  '.pdf',
  '.epub',
  '.mobi',
  '.azw',
  '.azw3',
  '.zip',
  '.png',
  '.jpg',
  '.jpeg',
  '.webp',
  '.gif',
  '.bmp',
  '.mp3',
  '.m4a',
  '.flac',
  '.wav',
  '.ogg',
  '.aac',
  '.opus',
  '.mp4',
  '.mkv',
  '.avi',
  '.mov',
  '.flv',
  '.webm',
  '.m4v',
  '.ts',
}.contains(p.extension(path).toLowerCase());

typedef CloudSharedFile = ({String name, String? id, int? bytes});

final class CloudShareItem {
  const CloudShareItem(this.file, this.folders);

  final CloudSharedFile file;
  final List<String> folders;

  bool inside(List<String> directory) {
    if (folders.length < directory.length) return false;
    for (var index = 0; index < directory.length; index++) {
      if (folders[index] != directory[index]) return false;
    }
    return true;
  }
}

typedef CloudShareListing = ({List<CloudShareItem> files, bool truncated});

PublicationSharedFile? sharedPublication(CloudSharedFile file) {
  final format = PublicationFormat.fromName(file.name);
  if (format == null || (file.bytes ?? 0) > format.maxBytes) return null;
  return (name: file.name, id: file.id, format: format, bytes: file.bytes);
}

import 'dart:io';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/media_http_client.dart';

String? publicationStrongEtag(HttpPayload response) {
  final value = response.response.headers.value('etag')?.trim();
  return value != null &&
          RegExp(r'^"[^"\x00-\x20\x7f]{1,248}"$').hasMatch(value)
      ? value
      : null;
}

(int, int, int)? publicationResponseRange(HttpPayload response) {
  final header = response.response.headers.value(
    HttpHeaders.contentRangeHeader,
  );
  final match = RegExp(
    r'^bytes (\d{1,12})-(\d{1,12})/(\d{1,12})$',
  ).firstMatch(header ?? '');
  return match == null
      ? null
      : (int.parse(match[1]!), int.parse(match[2]!), int.parse(match[3]!));
}

final class PublicationRangeWriter {
  PublicationRangeWriter(this.file, {this.beforeWrite});

  final RandomAccessFile file;
  final Future<void> Function(int bytes)? beforeWrite;
  Future<void> _tail = Future.value();

  Future<T> _serialize<T>(Future<T> Function() write) {
    final next = _tail.then((_) => write());
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> write(int offset, List<int> bytes, CancellationToken token) =>
      _serialize(() async {
        token.check();
        await beforeWrite?.call(bytes.length);
        await file.setPosition(offset);
        token.check();
        await file.writeFrom(bytes);
      });

  Future<void> flush() => _serialize(file.flush);
  Future<int> length() => _serialize(file.length);
}

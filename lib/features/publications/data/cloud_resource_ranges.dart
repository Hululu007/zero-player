import 'dart:io';
import 'dart:math';

import '../../../core/network/cancellation_token.dart';
import '../domain/publication.dart';
import 'cloud_range_checkpoint.dart';
import 'publication_http.dart';
import 'publication_ranges.dart';
import 'publication_website_markup.dart';

final class CloudResourceRanges {
  const CloudResourceRanges(
    this.http,
    this.source,
    this.uri, {
    required this.total,
    required this.etag,
    required this.chunkBytes,
    this.concurrency = 3,
  });

  final PublicationHttp http;
  final PublicationDownload source;
  final Uri uri;
  final int total;
  final String etag;
  final int chunkBytes;
  final int concurrency;

  Future<void> save(
    File temporary,
    CancellationToken token, {
    required Future<void> Function(int bytes) beforeWrite,
    required void Function(int, int) onProgress,
    ({CloudRangeCheckpoint storage, void Function() authorize})? checkpoint,
  }) async {
    final output = await temporary.open(mode: FileMode.write);
    final writer = PublicationRangeWriter(output, beforeWrite: beforeWrite);
    final run = CancellationToken();
    final unlink = token.listen(run.cancel);
    var received = 0;
    var next = 0;
    var restored = 0;
    var keepPrefix = false;
    var completed = false;
    final completeRanges = <int>{};
    Object? failure;
    StackTrace? failureStack;

    void written(int bytes) {
      received += bytes;
      onProgress(received, total);
    }

    Future<void> work() async {
      while (!run.isCancelled && next < total) {
        final start = next;
        next = min(start + chunkBytes, total);
        try {
          await _saveRange(start, next - 1, writer, run, written);
          if (checkpoint != null && start < checkpoint.storage.maxPrefix) {
            completeRanges.add(start);
          }
        } catch (error, stack) {
          failure ??= error;
          failureStack ??= stack;
          run.cancel();
        }
      }
    }

    try {
      checkpoint?.authorize();
      restored = await checkpoint?.storage.restore(writer, run) ?? 0;
      next = received = restored;
      onProgress(restored, total);
      await Future.wait(List.generate(concurrency.clamp(1, 3), (_) => work()));
      token.check();
      if (failure != null) Error.throwWithStackTrace(failure!, failureStack!);
      if (received != total || await writer.length() != total) {
        throw const PublicationFailure(PublicationProblem.invalid);
      }
      await writer.flush();
      completed = true;
    } on Exception catch (error) {
      keepPrefix =
          error is RequestCancelled ||
          (error is! FileSystemException && isPublicationNetworkFailure(error));
      rethrow;
    } finally {
      unlink();
      await output.close();
      if (checkpoint != null) {
        try {
          if (completed && restored != 0) {
            await checkpoint.storage.clear();
          } else if (keepPrefix) {
            var prefix = restored;
            while (completeRanges.contains(prefix)) {
              prefix += chunkBytes;
            }
            if (prefix > restored) {
              await checkpoint.storage.retain(
                temporary,
                prefix,
                checkpoint.authorize,
              );
            }
          }
        } on Exception {
          // A disposable checkpoint must not change the transfer result.
        }
      }
    }
  }

  Future<void> _saveRange(
    int start,
    int end,
    PublicationRangeWriter writer,
    CancellationToken token,
    void Function(int bytes) written,
  ) async {
    var position = start;
    var retries = 0;
    while (position <= end) {
      try {
        final response = await http.openDownload(
          source,
          token,
          uri: uri,
          range: 'bytes=$position-$end',
          ifRange: etag,
        );
        final status = response.response.statusCode;
        final length = response.response.contentLength;
        if (status != HttpStatus.partialContent ||
            response.uri.origin != uri.origin ||
            response.uri.path != uri.path ||
            publicationResponseRange(response) != (position, end, total) ||
            publicationStrongEtag(response) != etag ||
            !identityPublicationEncoding(response) ||
            publicationWebsiteHtml(
              response.response.headers.contentType?.mimeType,
            ) ||
            (length >= 0 && length != end - position + 1)) {
          await discardPublicationResponse(response);
          throw publicationHttpFailure(response);
        }
        await for (final chunk in response.body) {
          token.check();
          http.authorize(response.uri);
          if (chunk.length > end + 1 - position) {
            throw const PublicationFailure(PublicationProblem.invalid);
          }
          await writer.write(position, chunk, token);
          position += chunk.length;
          written(chunk.length);
        }
        if (position <= end) {
          throw const PublicationFailure(PublicationProblem.network);
        }
      } on Exception catch (error) {
        token.check();
        if (position > end ||
            retries++ >= 2 ||
            error is FileSystemException ||
            !isPublicationNetworkFailure(error)) {
          rethrow;
        }
      }
    }
  }
}

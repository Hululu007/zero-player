import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'cancellation_token.dart';

Future<void> serveLocalFile(
  HttpRequest request,
  File file, {
  String? contentType,
  CancellationToken? cancellation,
}) async {
  cancellation?.check();
  if (!await file.exists()) {
    request.response.statusCode = 404;
    return;
  }
  final size = await file.length();
  await _serveRange(request, size, file.openRead, contentType, cancellation);
}

Future<void> serveLocalBytes(
  HttpRequest request,
  Uint8List bytes, {
  required String contentType,
  required CancellationToken cancellation,
}) => _serveRange(
  request,
  bytes.length,
  (start, end) async* {
    const chunkSize = 32 << 10;
    for (var offset = start; offset < end; offset += chunkSize) {
      cancellation.check();
      yield Uint8List.sublistView(
        bytes,
        offset,
        (offset + chunkSize).clamp(offset, end),
      );
    }
  },
  contentType,
  cancellation,
);

Future<void> _serveRange(
  HttpRequest request,
  int size,
  Stream<List<int>> Function(int, int) chunks,
  String? contentType,
  CancellationToken? cancellation,
) async {
  cancellation?.check();
  var start = 0;
  var end = size - 1;
  final range = request.headers.value('range');
  if (range != null) {
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range);
    if (size == 0 ||
        match == null ||
        (match[1]!.isEmpty && match[2]!.isEmpty)) {
      _rejectRange(request.response, size);
      return;
    }
    if (match[1]!.isEmpty) {
      start = size - _boundedOffset(match[2]!, size);
    } else {
      start = _boundedOffset(match[1]!, size);
      if (match[2]!.isNotEmpty) end = _boundedOffset(match[2]!, size - 1);
    }
    if (start > end || start >= size) {
      _rejectRange(request.response, size);
      return;
    }
    request.response.statusCode = 206;
    request.response.headers.set('content-range', 'bytes $start-$end/$size');
  }
  request.response.headers.set('accept-ranges', 'bytes');
  if (contentType != null) {
    request.response.headers.set('content-type', contentType);
  }
  request.response.contentLength = end - start + 1;
  if (request.method != 'HEAD') {
    final stream = chunks(start, end + 1);
    await request.response.addStream(
      cancellation == null ? stream : _untilCancelled(stream, cancellation),
    );
  }
}

Stream<List<int>> _untilCancelled(
  Stream<List<int>> source,
  CancellationToken cancellation,
) {
  late StreamController<List<int>> controller;
  StreamSubscription<List<int>>? subscription;
  void Function()? unlink;
  void finish() {
    if (!controller.isClosed) unawaited(controller.close());
  }

  controller = StreamController<List<int>>(
    sync: true,
    onListen: () {
      subscription = source.listen(
        (bytes) {
          if (!cancellation.isCancelled && !controller.isClosed) {
            controller.add(bytes);
          }
        },
        onError: (Object error, StackTrace stack) {
          if (!controller.isClosed) controller.addError(error, stack);
        },
        onDone: finish,
      );
      unlink = cancellation.listen(() {
        unawaited(subscription?.cancel());
        finish();
      });
    },
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    onCancel: () async {
      unlink?.call();
      await subscription?.cancel();
    },
  );
  return controller.stream;
}

int _boundedOffset(String digits, int limit) {
  // A valid HTTP range can exceed Dart's native integer width. Compare before
  // converting so oversized ends/suffixes still serve the available bytes.
  final value = BigInt.parse(digits);
  return value > BigInt.from(limit) ? limit : value.toInt();
}

void _rejectRange(HttpResponse response, int size) {
  response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
  response.headers.set('content-range', 'bytes */$size');
}

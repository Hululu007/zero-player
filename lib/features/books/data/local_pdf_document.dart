import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pdfrx/pdfrx.dart';

Future<PdfDocument> openLocalPdfBytes(
  Uint8List bytes, {
  String? sourceName,
  bool useProgressiveLoading = false,
}) async {
  await pdfrxFlutterInitialize();
  if (!Platform.isWindows) {
    return PdfDocument.openData(
      bytes,
      sourceName: sourceName,
      useProgressiveLoading: useProgressiveLoading,
    );
  }

  // The Windows pdfrx callback reader for files above 1 MiB can miss a
  // wake-up. The caller already has a size-checked snapshot in memory, so
  // let PDFium use that snapshot without an asynchronous file callback.
  return PdfDocument.openCustom(
    read: (buffer, position, size) {
      if (position < 0 || position > bytes.length) return -1;
      final length = math.min(size, bytes.length - position);
      buffer.setRange(0, length, bytes, position);
      return length;
    },
    fileSize: bytes.length,
    maxSizeToCacheOnMemory: bytes.length,
    sourceName: sourceName ?? 'data%${sha256.convert(bytes)}',
    useProgressiveLoading: useProgressiveLoading,
  );
}

import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/android_book_document.dart';
import 'book_work_archive_file.dart';
import 'local_book.dart';
import 'local_book_work_file.dart';

final class LocalBookPicker {
  const LocalBookPicker({
    this.android,
    this.temporaryDirectory = getTemporaryDirectory,
  });

  final bool? android;
  final Future<Directory> Function() temporaryDirectory;

  static const _formats = {
    'txt': 'text/plain',
    'epub': 'application/epub+zip',
    'pdf': 'application/pdf',
    LocalBookWorkFile.extension: 'application/octet-stream',
  };
  static const _unavailable = FormatException('无法读取所选文件，请重新选择');
  static const _space = FormatException('设备可用空间不足，无法导入所选文件');

  Future<T?> read<T>(
    CancellationToken token,
    Future<T> Function(File) use, {
    String? originalFormat,
  }) async {
    token.check();
    if (!(android ?? Platform.isAndroid)) {
      final formats = originalFormat == null
          ? _formats
          : {originalFormat: _formats[originalFormat]!};
      final selected = await openFile(
        acceptedTypeGroups: [
          XTypeGroup(
            label: originalFormat == null ? '电子书与作品包' : '电子书原件',
            extensions: formats.keys.toList(),
            mimeTypes: formats.values.toList(),
          ),
        ],
      );
      token.check();
      return selected == null ? null : use(File(selected.path));
    }

    Directory? staged;
    try {
      final file = await AndroidBookDocument.use(
        AndroidBookSelection.local,
        token,
        (document) async {
          final (limit, expected) = _sizeLimits(document, originalFormat);
          final available = await AndroidBookDocument.cacheAvailableBytes();
          token.check();
          if (available == null) throw _unavailable;
          if (available < (expected ?? 1)) throw _space;
          final root = await temporaryDirectory();
          final folder = staged = await root.createTemp('zero-book-import-');
          final file = File(p.join(folder.path, document.name));
          await _copy(document, file, token, limit, expected, available);
          return file;
        },
        originalFormat: originalFormat,
      );
      token.check();
      return file == null ? null : await use(file);
    } on PlatformException {
      token.check();
      throw _unavailable;
    } on FileSystemException catch (error) {
      token.check();
      if (error.osError?.errorCode == 28) throw _space;
      rethrow;
    } finally {
      await staged?.delete(recursive: true);
    }
  }

  (int, int?) _sizeLimits(
    AndroidBookDocument document,
    String? originalFormat,
  ) {
    final extension = p.extension(document.name).toLowerCase();
    if (document.name.contains('\u0000') ||
        !_formats.containsKey(extension.replaceFirst('.', '')) ||
        (originalFormat != null && extension != '.$originalFormat')) {
      throw const FormatException('请选择支持的电子书或作品包');
    }
    final work = extension == '.${LocalBookWorkFile.extension}';
    final limit = work ? BookWorkArchiveReader.maxFileBytes : maxLocalBookBytes;
    final size = document.size;
    if (size != null && (size <= 0 || size > limit)) {
      throw FormatException(
        work ? '作品包超过大小限制或内容为空' : '电子书大小须在 128 MiB 以内且内容非空',
      );
    }
    return (limit, size);
  }

  Future<void> _copy(
    AndroidBookDocument document,
    File target,
    CancellationToken token,
    int limit,
    int? expected,
    int available,
  ) async {
    token.check();
    final output = await target.open(mode: FileMode.write);
    var written = 0;
    try {
      while (true) {
        token.check();
        final block = await document.readChunk();
        token.check();
        if (block == null) throw _unavailable;
        if (block.isEmpty) break;
        written += block.length;
        if (written > (expected ?? limit)) {
          throw const FormatException('所选文件长度或大小限制不符');
        }
        if (written > available) throw _space;
        await output.writeFrom(block);
      }
      await output.flush();
    } finally {
      await output.close();
    }
    if (written == 0 || (expected != null && written != expected)) {
      throw const FormatException('所选文件为空或未读取完整');
    }
    token.check();
  }
}

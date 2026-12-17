import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/document_encoding.dart';
import '../domain/book.dart';

typedef LocalBook = ({
  String title,
  String author,
  List<({String title, String text})> sections,
});

const maxLocalBookBytes = 128 * 1024 * 1024;

Future<Uint8List> readLocalBookBytes(
  File file, {
  CancellationToken? cancellation,
}) async {
  const invalidSize = FormatException('电子书大小须在 128 MiB 以内且内容非空');
  cancellation?.check();
  if (await file.length() > maxLocalBookBytes) throw invalidSize;
  final buffer = BytesBuilder(copy: false);
  await for (final chunk in file.openRead(0, maxLocalBookBytes + 1)) {
    cancellation?.check();
    buffer.add(chunk);
  }
  cancellation?.check();
  if (buffer.isEmpty || buffer.length > maxLocalBookBytes) throw invalidSize;
  return buffer.takeBytes();
}

Future<LocalBook> parseTextBookOffThread(String filename, List<int> bytes) =>
    Isolate.run(() => _txt(p.basenameWithoutExtension(filename), bytes));

LocalBook _txt(String title, List<int> bytes) {
  return parseTextBookContents(title, _decodeLocalText(bytes));
}

LocalBook parseTextBookContents(String title, String text) {
  if (text.contains('\u0000')) throw const FormatException('文件不是支持的文本编码');
  final sections = <({String title, String text})>[];
  final buffer = StringBuffer();
  final heading = RegExp(r'^\s*第.{1,12}[章节卷回篇]');
  void finish() {
    final body = buffer.toString().trim();
    buffer.clear();
    if (body.isEmpty) return;
    final line = body.split('\n').first;
    sections.add((
      title: line.length < 80 && heading.hasMatch(line)
          ? bookLabel(line)
          : '第 ${sections.length + 1} 节',
      text: body,
    ));
  }

  for (final line in const LineSplitter().convert(text)) {
    if (buffer.length >= 20000 ||
        (line.length < 80 && heading.hasMatch(line))) {
      finish();
    }
    if (line.length > 250000) throw const FormatException('TXT 单行超过大小限制');
    buffer.writeln(line);
  }
  finish();
  return (title: bookLabel(title), author: '', sections: sections);
}

/// A local TXT can carry an explicit UTF-16 BOM. Keep the network charset
/// fallback unchanged; reject truncated units and unpaired surrogates here.
String _decodeLocalText(List<int> bytes) {
  final little = bytes.length >= 2 && bytes[0] == 0xff && bytes[1] == 0xfe;
  final big = bytes.length >= 2 && bytes[0] == 0xfe && bytes[1] == 0xff;
  if (!little && !big) return decodeDocumentText(bytes);
  if (bytes.length.isOdd) throw const FormatException('UTF-16 正文被截断');
  final units = <int>[
    for (var i = 2; i < bytes.length; i += 2)
      little ? bytes[i] | bytes[i + 1] << 8 : bytes[i] << 8 | bytes[i + 1],
  ];
  for (var i = 0; i < units.length; i++) {
    if (units[i] >= 0xd800 && units[i] <= 0xdbff) {
      if (++i >= units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
        throw const FormatException('UTF-16 代理对损坏');
      }
    } else if (units[i] >= 0xdc00 && units[i] <= 0xdfff) {
      throw const FormatException('UTF-16 代理对损坏');
    }
  }
  return String.fromCharCodes(units);
}

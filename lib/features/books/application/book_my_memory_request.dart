import 'dart:convert';

import 'book_text_model_request.dart';

/// An anonymous MyMemory lookup for one explicitly selected passage.
final class BookMyMemoryRequest {
  factory BookMyMemoryRequest({
    required String text,
    required String source,
    required String target,
  }) {
    if (!supportsSelection(text)) {
      throw const FormatException('MyMemory 需要非空选区，单次最多 500 个 UTF-8 字节');
    }
    final from = BookAzureTranslationRequest.languageCode(source);
    final to = BookAzureTranslationRequest.languageCode(target);
    if (from == to) throw const FormatException('原文语言与目标语言需要不同');
    return BookMyMemoryRequest._(text, from, to);
  }

  const BookMyMemoryRequest._(this.text, this.source, this.target);

  static final destination = Uri.https('api.mymemory.translated.net', '/get');
  static const maxSelectionBytes = 500;
  static const anonymousDailyCharacters = 5000;

  static bool supportsSelection(String text) =>
      text.length <= maxSelectionBytes &&
      text.trim().isNotEmpty &&
      utf8.encode(text).length <= maxSelectionBytes;

  final String text;
  final String source;
  final String target;

  int get characters => text.runes.length;

  Uri get requestUri => destination.replace(
    queryParameters: {'q': text, 'langpair': '$source|$target'},
  );

  String readReply(String response) {
    const invalidReply = FormatException('MyMemory 未返回可用的译文');
    final Object? payload;
    try {
      payload = jsonDecode(response);
    } on FormatException {
      throw invalidReply;
    }
    if (payload is! Map) throw invalidReply;
    final status = payload['responseStatus'];
    if (payload['quotaFinished'] == true || status == 429 || status == '429') {
      throw const FormatException('MyMemory 已限流或达到额度，请稍后重试');
    }
    if (status != 200 && status != '200') throw invalidReply;
    if (payload['responseData'] case {
      'translatedText': final String text,
    } when text.trim().isNotEmpty) {
      return text.trim();
    }
    throw invalidReply;
  }
}

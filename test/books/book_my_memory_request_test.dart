import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/application/book_my_memory_request.dart';

void main() {
  test(
    'only the selected UTF-8 text and language pair enter the fixed query',
    () {
      const text = '铜铃😊 & ? #';
      final request = _query(text);
      expect(request.requestUri.origin, 'https://api.mymemory.translated.net');
      expect(request.requestUri.path, '/get');
      expect(request.requestUri.queryParameters, {
        'q': text,
        'langpair': 'zh-CN|en',
      });
      expect(request.requestUri.fragment, isEmpty);
      expect(BookMyMemoryRequest.destination.hasQuery, isFalse);
      expect(request.characters, text.runes.length);
    },
  );

  test('short selection limit is measured in UTF-8 bytes', () {
    final text = '${List.filled(165, '铜').join()}😊a';
    expect(utf8.encode(text), hasLength(500));
    expect(_query(text).text, text);
    expect(() => _query('${text}a'), throwsFormatException);
    expect(() => _query(' '), throwsFormatException);
    expect(() => _query('铜铃', source: 'zh-CN&mt=0'), throwsFormatException);
    expect(() => _query('铜铃', target: 'zh-cn'), throwsFormatException);
  });

  test('only successful nonempty translations become readable results', () {
    final request = _query('铜铃');
    String reply(Object status, String text, {bool quota = false}) =>
        jsonEncode({
          'responseStatus': status,
          'quotaFinished': quota,
          'responseData': {'translatedText': text},
        });

    expect(request.readReply(reply(200, 'The bell')), 'The bell');
    expect(request.readReply(reply('200', ' The bell ')), 'The bell');
    expect(
      () => request.readReply(reply(429, 'provider message')),
      throwsFormatException,
    );
    expect(
      () => request.readReply(reply(200, 'provider message', quota: true)),
      throwsFormatException,
    );
    expect(
      () => request.readReply(reply(503, 'provider message')),
      throwsFormatException,
    );
    expect(() => request.readReply(reply(200, ' ')), throwsFormatException);
    expect(() => request.readReply('invalid response'), throwsFormatException);
  });
}

BookMyMemoryRequest _query(
  String text, {
  String source = 'zh-cn',
  String target = 'en',
}) => BookMyMemoryRequest(text: text, source: source, target: target);

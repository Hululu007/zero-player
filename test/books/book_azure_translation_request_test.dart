import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/application/book_text_model_request.dart';

const _quote = '甲\t😀 & <北风>\n';
final _global = Uri.https('api.cognitive.microsofttranslator.com');

void main() {
  test(
    'Translator meters the exact submitted text and builds a versioned URL',
    () {
      final request = BookAzureTranslationRequest(
        address: _global,
        text: _quote,
        source: 'ZH-hans',
        target: 'pt-br',
      );
      expect(
        request.endpoint.toString(),
        'https://api.cognitive.microsofttranslator.com/translate?api-version=3.0&from=zh-Hans&to=pt-BR',
      );
      expect(jsonDecode(request.jsonBody), [
        {'Text': _quote},
      ]);
      expect(request.characters, _quote.length);
      expect(request.byteLength, utf8.encode(request.jsonBody).length);
      expect(request.completionTokens, 0);
    },
  );

  test('Translator preserves custom paths and supports source autodetection', () {
    final custom = BookAzureTranslationRequest(
      address: Uri.https(
        'translator-resource.cognitiveservices.azure.com',
        '/',
      ),
      text: _quote,
      target: 'zh-Hant',
      source: ' ',
    );
    expect(
      custom.endpoint.toString(),
      'https://translator-resource.cognitiveservices.azure.com/translator/text/v3.0/translate?api-version=3.0&to=zh-Hant',
    );
    final proxy = BookAzureTranslationRequest(
      address: Uri.https(
        'translator-fixture.example:8443',
        '/custom/translate/',
      ),
      text: _quote,
      target: 'sr-Cyrl',
    );
    expect(proxy.endpoint.path, '/custom/translate');
    expect(proxy.endpoint.port, 8443);
    expect(proxy.endpoint.queryParameters, {
      'api-version': '3.0',
      'to': 'sr-Cyrl',
    });
  });

  test('Translator requires one complete result in the reviewed language', () {
    final request = BookAzureTranslationRequest(
      address: _global,
      text: _quote,
      target: 'en',
    );
    expect(
      request.readReply(
        '[{"detectedLanguage":{"language":"zh-Hans","score":1},'
        '"translations":[{"to":"en","text":"North wind."}]}]',
      ),
      (content: 'North wind.', tokens: null),
    );
    for (final invalid in [
      '[{"translations":[]}]',
      '[{"translations":[{"to":"de","text":"North wind."}]}]',
      '[{"translations":[{"to":"en","text":" " }]}]',
      '[{"translations":[{"to":"en","text":"A"},{"to":"en","text":"B"}]}]',
      '[{"translations":[{"to":"en","text":"Partial reply',
    ]) {
      expect(() => request.readReply(invalid), throwsFormatException);
    }
  });

  test(
    'Translator rejects query parameters and invalid languages in a profile request',
    _rejectsInvalidProfile,
  );
}

void _rejectsInvalidProfile() {
  for (final address in [
    _global.replace(scheme: 'http'),
    _global.replace(query: 'key=fixture'),
    _global.replace(fragment: 'translate'),
  ]) {
    expect(
      () => BookAzureTranslationRequest(
        address: address,
        text: _quote,
        target: 'en',
      ),
      throwsFormatException,
    );
  }
  for (final value in ['英文', 'en&to=fr', 'en\nzz']) {
    expect(
      () => BookAzureTranslationRequest.languageCode(value),
      throwsFormatException,
    );
  }
}

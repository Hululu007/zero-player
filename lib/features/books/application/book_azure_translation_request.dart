part of 'book_text_model_request.dart';

/// One reviewed source block and one target. Text is carried only in JSON.
final class BookAzureTranslationRequest extends BookTextModelRequest {
  factory BookAzureTranslationRequest({
    required Uri address,
    required String text,
    required String target,
    String? source,
  }) {
    if (text.trim().isEmpty || text.length > 50000) {
      throw const FormatException('请选择可翻译的正文，单次最多 50000 字符');
    }
    final to = languageCode(target);
    final from = sourceCode(source);
    return BookAzureTranslationRequest._(
      _endpoint(address, to, from),
      jsonEncode([
        {'Text': text},
      ]),
      to,
      from,
      text.length,
    );
  }

  BookAzureTranslationRequest._(
    Uri endpoint,
    String body,
    this.target,
    this.source,
    this.characters,
  ) : super._(ModelServiceProtocol.azureTranslator, endpoint, '', body, 0);

  static const version = 'azure-translator-v3-plain-text-v1';
  static const defaultTarget = 'zh-Hans';
  static final _language = RegExp(r'^[A-Za-z]{2,3}(?:-[A-Za-z0-9]{2,8}){0,3}$');
  final String target;
  final String? source;
  @override
  final int characters;

  static String? sourceCode(String? input) {
    if (input == null || input.trim().isEmpty) return null;
    return languageCode(input);
  }

  static String languageCode(String input) {
    final value = input.trim();
    if (_language.matchAsPrefix(value)?.end != value.length) {
      throw const FormatException('请输入语言代码，如 en 或 zh-Hans');
    }
    final parts = value.toLowerCase().split('-');
    return [
      parts.first,
      for (final part in parts.skip(1))
        switch (part.length) {
          2 => part.toUpperCase(),
          4 => '${part[0].toUpperCase()}${part.substring(1)}',
          _ => part,
        },
    ].join('-');
  }

  static Uri _endpoint(Uri address, String to, String? from) {
    NetworkTargetPolicy.validateUri(address);
    if (address.scheme != 'https' || address.hasQuery || address.hasFragment) {
      throw const FormatException('在线翻译需要有效的 HTTPS 服务地址');
    }
    final path = _endpointSegments(address);
    return address.replace(
      pathSegments: [
        if (path.isEmpty &&
            address.host.endsWith('.cognitiveservices.azure.com')) ...[
          'translator',
          'text',
          'v3.0',
        ],
        ...path,
        if (path.lastOrNull != 'translate') 'translate',
      ],
      queryParameters: {'api-version': '3.0', 'from': ?from, 'to': to},
    );
  }

  @override
  Uri boundEndpoint(ModelService service) =>
      _endpoint(service.endpoint, target, source);

  @override
  BookTextModelReply readReply(String response) {
    final body = _decodeModelTextResponse(response);
    if (body case [
      {'translations': [{'to': final String to, 'text': final String text}]},
    ] when to.toLowerCase() == target.toLowerCase() && text.trim().isNotEmpty) {
      return (content: text.trim(), tokens: null);
    }
    throw const FormatException('在线译文不完整或目标语言不符');
  }
}

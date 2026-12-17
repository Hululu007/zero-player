import 'dart:convert';
import 'dart:isolate';

import '../../../sources/domain/video_source.dart';
import '../../domain/book.dart';
import 'legado_request.dart';

typedef LegadoSpeechRequest = ({
  Uri uri,
  Map<String, String>? form,
  String? ssml,
  String? format,
});
typedef LegadoVoices = ({List<LegadoSpeechEngine> voices, int skipped});

/// httpTTS is data. Never forward a login script, credentials, custom headers
/// or arbitrary expressions from a third-party file to the speech endpoint.
final class LegadoSpeechEngine {
  LegadoSpeechEngine._(
    this.name,
    this.url,
    this.endpoint,
    this._form, [
    this._ssml,
  ]);
  final _SpeechMarkup? _ssml;
  final String name, url;
  final Uri endpoint;
  final String? _form;
  String get id => stableId(_ssml == null ? url : url + _ssml.format);
  Map<String, String> toJson() => {
    'name': name,
    'url': url,
    if (_ssml != null)
      'header': jsonEncode({
        'Content-Type': 'text/plain',
        'Format': _ssml.format,
      }),
  };

  static final _param = RegExp(r'\{\{([^{}]+)\}\}');
  static final _privateField = RegExp(
    r'(?:^|[?&])(?:access_?token|token|tok|api[_-]?key|key|password|authorization|cookie|signature|secret|auth|session|sid)=',
    caseSensitive: false,
  );
  static final _speed = RegExp(
    r'^(?:String\()?\(speakSpeed\+(\d{1,2})\)/10\+(\d{1,2})\)?$',
  );

  factory LegadoSpeechEngine.parse(Map data) {
    const invalid = FormatException('该引擎需要登录、脚本或不支持的请求格式');
    final name = bookLabel(data['name'], 100);
    final raw = data['url'];
    if (name.isEmpty ||
        raw is! String ||
        raw.isEmpty ||
        raw.length > 4096 ||
        [
          'loginUrl',
          'loginCheckJs',
          'loginUi',
          'jsLib',
        ].any((key) => (data[key] ?? '').toString().trim().isNotEmpty) ||
        RegExp(
          r'@js:|<js>|[\x00-\x08\x0b\x0c\x0e-\x1f]',
          caseSensitive: false,
        ).hasMatch(raw)) {
      throw invalid;
    }
    final url = raw.trim();
    final address = legadoAddressPart(url);
    final base = address.split('?').first;
    if (base.contains('{') || address.contains('#') || address.contains(r'\')) {
      throw invalid;
    }
    final endpoint = legacyBookUri(Uri.parse(base));
    String? form;
    if (address.length != url.length) {
      final options = decodeLegadoJson(
        url.substring(url.indexOf(',', address.length) + 1),
      );
      if (options is! Map ||
          options.keys.any((k) => k != 'method' && k != 'body') ||
          options['method'].toString().toUpperCase() != 'POST' ||
          options['body'] is! String) {
        throw invalid;
      }
      form = options['body'] as String;
      if (form.trim().startsWith('{') || form.split('&').length > 40) {
        throw invalid;
      }
    }
    final header = data['header'];
    if (header != null && header.toString().trim().isNotEmpty) {
      if (form == null || address != base) throw invalid;
      final markup = _SpeechMarkup.parse(header, form);
      return LegadoSpeechEngine._(name, url, endpoint, null, markup);
    }
    if (form?.trimLeft().startsWith('<') == true) throw invalid;
    final params = '${address.substring(base.length)}&${form ?? ''}';
    final stripped = params.replaceAll(_param, '');
    if (_privateField.hasMatch(Uri.decodeComponent(params)) ||
        stripped.contains('{') ||
        stripped.contains('}') ||
        _param
                .allMatches(params)
                .where((m) => m[1]!.contains('speakText'))
                .length !=
            1) {
      throw invalid;
    }
    final engine = LegadoSpeechEngine._(name, url, endpoint, form);
    engine.request('测试');
    return engine;
  }

  LegadoSpeechRequest request(String text) {
    if (text.isEmpty || text.length > 64) {
      throw const FormatException('朗读片段长度无效');
    }
    if (_ssml != null) {
      return (
        uri: endpoint,
        form: null,
        ssml: _ssml.render(text),
        format: _ssml.format,
      );
    }
    String render(String template) =>
        template.replaceAllMapped(_param, (match) {
          final name = match[1]!.replaceAll(RegExp(r'\s+'), '');
          switch (name) {
            case 'speakText':
            case 'encodeURIComponent(speakText)':
            case 'java.encodeURI(speakText)':
            case '(java.encodeURI(speakText))':
              return Uri.encodeComponent(text);
            case 'java.encodeURI(java.encodeURI(speakText))':
              return Uri.encodeComponent(Uri.encodeComponent(text));
            case 'speakSpeed':
              return '5';
            default:
              final speed = _speed.firstMatch(name);
              if (speed == null) throw const FormatException('暂不支持此朗读表达式');
              return ((5 + int.parse(speed[1]!)) / 10 + int.parse(speed[2]!))
                  .toString();
          }
        });
    var uri = legacyBookUri(Uri.parse(render(legadoAddressPart(url))));
    // The published DUI collection sets a default voiceId and then overrides
    // it per voice. Sending both fields causes the service to return HTTP 400.
    if (uri.host == 'dds.dui.ai' &&
        uri.path == '/runtime/v1/synthesize' &&
        (uri.queryParametersAll['voiceId']?.length ?? 0) > 1) {
      final fields = uri.query.split('&');
      final last = fields.lastIndexWhere((item) => item.startsWith('voiceId='));
      uri = uri.replace(
        query: [
          for (final (i, item) in fields.indexed)
            if (i == last || !item.startsWith('voiceId=')) item,
        ].join('&'),
      );
    }
    if (uri.origin != endpoint.origin || uri.path != endpoint.path) {
      throw const FormatException('朗读目标已改变');
    }
    return (
      uri: uri,
      ssml: null,
      format: null,
      form: _form == null ? null : Uri.splitQueryString(render(_form)),
    );
  }
}

Future<LegadoVoices> parseLegadoVoices(String input) => Isolate.run(() {
  if (input.length > 1024 * 1024) throw const FormatException('朗读引擎文件过大');
  final raw = jsonDecode(input);
  final rows = raw is List ? raw : [raw];
  if (rows.length > 1000) throw const FormatException('朗读引擎条目过多');
  final voices = <String, LegadoSpeechEngine>{};
  for (final row in rows.whereType<Map>()) {
    try {
      final entry = LegadoSpeechEngine.parse(row);
      voices[entry.id] = entry;
    } on FormatException {
      continue;
    } on ArgumentError {
      continue;
    }
  }
  return (voices: voices.values.toList(), skipped: rows.length - voices.length);
});

/// The public voice collection uses an XML-escaping JS expression. Recognize
/// only that expression and rebuild SSML locally from typed attribute values.
final class _SpeechMarkup {
  const _SpeechMarkup(this.voice, this.style, this.degree, this.format);
  final String voice, style, degree, format;
  static const _escape =
      r"""{{String(speakText).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/'/g, '&apos;').replace(/</g, '&lt;').replace(/>/g, '&gt;')}}""";
  static final _template = RegExp(
    r'^<speak xmlns="http://www.w3.org/2001/10/synthesis" xmlns:mstts="http://www.w3.org/2001/mstts" xmlns:emo="http://www.w3.org/2009/10/emotionml" version="1\.0+" xml:lang="zh-CN"> '
    r'<voice name="(zh-CN-[a-zA-Z]{1,36}Neural)"> <mstts:express-as style="([a-zA-Z-]{1,32})" styledegree="([012]\.[0-9]{1,2})" *> '
    r'<prosody rate="\{\{speakSpeed \+ 55\}\}%" pitch="0%" volume="\+100%"> '
    '${RegExp.escape(_escape)}'
    r' </prosody> </mstts:express-as> </voice> </speak>$',
  );
  factory _SpeechMarkup.parse(Object header, String template) {
    const invalid = FormatException('不支持的在线朗读请求头或语音标记');
    final map = header is String ? jsonDecode(header) : header;
    if (map is! Map ||
        map.keys.any(
          (k) => !const {'Content-Type', 'Format', 'Authorization'}.contains(k),
        ) ||
        map['Content-Type'] != 'text/plain' ||
        !const {null, 'Bearer '}.contains(map['Authorization']) ||
        !const {
          'audio-24khz-48kbitrate-mono-mp3',
          'audio-48khz-192kbitrate-mono-mp3',
        }.contains(map['Format'])) {
      throw invalid;
    }
    final match = _template.firstMatch(
      template.trim().replaceAll(RegExp(r'\s+'), ' '),
    );
    if (match == null || double.parse(match[3]!) > 2) throw invalid;
    return _SpeechMarkup(
      match[1]!,
      match[2]!,
      match[3]!,
      map['Format'] as String,
    );
  }
  String render(String sentence) {
    final text = const HtmlEscape().convert(sentence);
    return '<speak xmlns="http://www.w3.org/2001/10/synthesis" xmlns:mstts="http://www.w3.org/2001/mstts" version="1.0" xml:lang="zh-CN">'
        '<voice name="$voice"><mstts:express-as style="$style" styledegree="$degree">'
        '<prosody rate="60%" pitch="0%" volume="+100%">$text</prosody>'
        '</mstts:express-as></voice></speak>';
  }
}

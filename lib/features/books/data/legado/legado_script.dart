import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:enough_convert/gbk.dart';

import '../../../../core/network/document_encoding.dart';
import '../book_html.dart';
import 'legado_script_budget.dart';
import 'legado_script_stub.dart'
    if (dart.library.ui) 'legado_script_flutter.dart'
    as engine;

final class LegadoNeedsDocument implements Exception {
  const LegadoNeedsDocument(this.address);
  final String address;
}

const _bridge = r'''
var __zpLegadoRequests, __zpLegadoBindings;
const java = (() => {
  const known = __zpLegadoKnown;
  const pending = [];
  __zpLegadoRequests = () => pending;
  const request = (method, ...args) => {
    const key = JSON.stringify([method, ...args]);
    if (Object.prototype.hasOwnProperty.call(known, key)) return known[key];
    if (pending.length < 8) pending.push([method, ...args]);
    throw new Error('Rule data pending');
  };
  const store = Object.assign(Object.create(null),
    typeof __zpBindings === 'object' ? __zpBindings : {});
  __zpLegadoBindings = () => Object.entries(store).slice(0,64)
    .filter(([k,v]) => k.length <= 128 && ['string','number','boolean'].includes(typeof v)
      && String(v).length <= 4096).map(([k,v]) => [k,String(v)]);
  let current = result;
  const dateText = (value, pattern = 'yyyy/MM/dd HH:mm') => {
    const d = new Date(Number(value));
    if (!Number.isFinite(d.getTime())) return '';
    const pad = n => String(n).padStart(2, '0');
    const fields = {yyyy:d.getFullYear(),MM:pad(d.getMonth()+1),dd:pad(d.getDate()),
      HH:pad(d.getHours()),mm:pad(d.getMinutes()),ss:pad(d.getSeconds())};
    return String(pattern).replace(/yyyy|MM|dd|HH|mm|ss/g, k => fields[k]);
  };
  const list = items => {
    Object.defineProperties(items, {
      get:{value:i => items[i]}, size:{value:() => items.length},
      first:{value:() => items[0]}, last:{value:() => items[items.length-1]},
      toArray:{value:() => items.slice()}, isEmpty:{value:() => !items.length}
    });
    return items;
  };
  const inputOf = input => typeof input === 'boolean' ? current : input;
  const getElements = (rule, input=current) =>
    list(request('elements',String(rule),inputOf(input)));
  // DOMs cross the isolate as bounded HTML strings. Read-only helpers
  // route back to the same selector and size checks as native rules.
  Object.defineProperties(String.prototype,{
    attr:{value:function(name){return request('node',String(name),String(this))}},
    text:{value:function(){return this.attr('text')}},
    ownText:{value:function(){return this.attr('ownText')}},
    html:{value:function(){return this.attr('html')}},
    outerHtml:{value:function(){return String(this)}},
    select:{value:function(rule){return getElements(rule,String(this))}},
    selectFirst:{value:function(rule){return this.select(rule).first()}}
  });
  return Object.freeze({
    ajaxAll: urls => list(Array.from(urls).slice(0,3).map(url=>request('ajax',String(url)))),
    connect: url => Object.freeze({body:()=>request('ajax',String(url))}),
    ajax: url => request('ajax', String(url)),
    getString: (rule, input = current) => request('string', String(rule), inputOf(input)),
    getStringList: (rule, input = current) => list(request('list', String(rule), inputOf(input))),
    getElements,
    getElement: (rule,input=current) => getElements(rule,input).first() ?? null,
    setContent: value => {current=value;return java;},
    getContent: () => current,
    getSource: () => source,
    // The caller already fetched a fresh details page for preUpdateJs.
    refreshTocUrl: () => '',
    timeFormat: dateText,
    timeFormatUTC: (value,pattern,offset=0) => dateText(Number(value)+
        (new Date(Number(value)).getTimezoneOffset()+Number(offset)*60)*60000,pattern),
    encodeURI: (text,charset) => charset && !/^utf-?8$/i.test(charset)
      ? request('encode',String(text),String(charset)) : encodeURIComponent(String(text)),
    decodeURI: text => decodeURIComponent(String(text).replace(/\+/g,' ')),
    htmlFormat: text => request('plainText',String(text)),
    md5Encode16: value => request('md5',String(value)).slice(8,24),
    hexEncode: value => request('hexEncode',String(value)),
    sha1Encode: value => request('sha1',String(value)),
    sha256Encode: value => request('sha256',String(value)),
    base64Encode: value => request('base64Encode', String(value)),
    base64Decode: value => request('base64Decode', String(value)),
    hexDecodeToString: value => request('hexDecode', String(value)),
    md5Encode: value => request('md5', String(value)),
    put: (key, value) => (store[key] = value),
    get: key => store[key] ?? '',
    log: () => {}, toast: () => {}, longToast: () => {},
  });
})();
// No shared browser cookies are attached to source requests.
const cookie = Object.freeze({removeCookie: () => ''});
source.key = source.bookSourceUrl;
const cache = Object.freeze({get: java.get, put: java.put});
source.getVariable = () => java.get('source.variable');
source.setVariable = value => java.put('source.variable', value);
source.getKey = () => source.bookSourceUrl;
source.getTag = () => source.bookSourceName;
for(const target of [source,book,chapter]){
  target.putVariable = java.put;
  target.getVariable = key => java.get(key ?? 'source.variable');
}
book.getBookUrl = () => book.bookUrl;
chapter.getTitle = () => chapter.title;
chapter.getUrl = () => chapter.url;
''';

Object? runLegadoScript(
  String script, {
  required String library,
  Map<String, String>? bindings,
  required Map<String, Object?> context,
  required Map<String, String> documents,
  required Object? Function(String method, String rule, Object? input) select,
}) {
  final known = <String, Object?>{};
  final budget = LegadoScriptBudget();
  // Check before building the JavaScript setup string, including initial DOM
  // values and source metadata supplied as context.
  LegadoScriptBudget().chargeJson(context);
  final variables = context.entries
      .map((item) => 'var ${item.key} = ${jsonEncode(item.value)};')
      .join('\n');
  for (var round = 0; round < 12; round++) {
    LegadoScriptBudget().chargeJson(known);
    final setup =
        'const __zpLegadoKnown = ${jsonEncode(known)};\n$variables\n$_bridge';
    final evaluation = engine.evaluateLegadoScript(setup, '$library\n$script');
    if (evaluation.requests.isEmpty) {
      if (evaluation.failed) {
        throw const FormatException('Legado 脚本接口不兼容或超过执行限制');
      }
      if (bindings != null && evaluation.bindings.isNotEmpty) {
        budget.chargeJson(evaluation.bindings);
        for (final pair in evaluation.bindings.take(64).whereType<List>()) {
          if (pair.length == 2 &&
              pair[0] is String &&
              pair[1] is String &&
              (pair[0] as String).length <= 128 &&
              (pair[1] as String).length <= 4096 &&
              (bindings.length < 64 || bindings.containsKey(pair[0]))) {
            bindings[pair[0] as String] = pair[1] as String;
          }
        }
      }
      return evaluation.value;
    }
    var progressed = false;
    for (final request in evaluation.requests.whereType<List>().take(8)) {
      if (request.length < 2 ||
          request[0] is! String ||
          request[1] is! String) {
        continue;
      }
      // Bound nested request values before materializing their JSON key.
      LegadoScriptBudget(3 * 1024 * 1024).chargeJson(request);
      final id = jsonEncode(request);
      if (known.containsKey(id)) continue;
      final method = request[0] as String;
      final value = request[1] as String;
      final result = _result(method, value, request, documents, select);
      budget.chargeJson(id);
      budget.chargeJson(result);
      known[id] = result;
      progressed = true;
    }
    if (!progressed) break;
  }
  throw const FormatException('Legado 脚本辅助调用超过限制');
}

Object? _result(
  String method,
  String value,
  List request,
  Map<String, String> documents,
  Object? Function(String, String, Object?) select,
) {
  return switch (method) {
    'ajax' => documents[value] ?? (throw LegadoNeedsDocument(value)),
    'node' ||
    'string' ||
    'list' ||
    'elements' when request.length == 3 => select(method, value, request[2]),
    'base64Encode' => base64Encode(utf8.encode(value)),
    'base64Decode' => utf8.decode(base64.decode(value), allowMalformed: true),
    'hexDecode' => _hex(value),
    'encode'
        when request.length == 3 &&
            const {
              'gbk',
              'gb2312',
              'gb18030',
              'cp936',
            }.contains(request[2].toString().toLowerCase()) =>
      encodeDocumentComponent(value, gbk),
    'plainText' => plainBookText(parseBookHtml(value)),
    'hexEncode' =>
      utf8.encode(value).map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
    'sha1' => sha1.convert(utf8.encode(value)).toString(),
    'sha256' => sha256.convert(utf8.encode(value)).toString(),
    'md5' => md5.convert(utf8.encode(value)).toString(),
    _ => throw const FormatException('Legado 脚本辅助接口无效'),
  };
}

String _hex(String input) {
  if (input.length.isOdd) throw const FormatException('Legado 脚本的十六进制数据无效');
  return utf8.decode([
    for (var i = 0; i < input.length; i += 2)
      int.parse(input.substring(i, i + 2), radix: 16),
  ], allowMalformed: true);
}

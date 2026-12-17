import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html;
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';
import 'package:zero_player/features/books/data/legado/legado_script.dart';
import 'package:zero_player/features/books/data/legado/legado_web_dom.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/legado_web_options.dart';

BookSource _source([
  String search = '/s,{"webView":true}',
  String link = 'a@href',
]) => parseBookSourceRecord({
  'bookSourceName': '动态页面',
  'bookSourceUrl': 'https://novels.example',
  'searchUrl': search,
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'ruleToc': {'chapterList': 'li', 'chapterName': 'a@text', 'chapterUrl': link},
  'ruleContent': {'content': 'p@text', 'webJs': 'document.body.innerHTML'},
});

void _webAddressTests() {
  test(
    'page capture approval is distinct from web options and rule rendering',
    () {
      final source = _source(
        '/search',
        r'''@js:java.webViewGetSource(result,baseUrl,null,'.*/book');java.webViewGetOverrideUrl(result,baseUrl,null,'.*/go')''',
      );
      final copy = BookSource.fromJson(source.toJson());
      expect(copy.needsScriptReview, isTrue);
      expect(copy.legado!.callsWebSource, isTrue);
      expect(copy.legado!.callsWebNavigation, isTrue);
      expect(copy.legado!.callsWebView, isFalse);
      expect(copy.legado!.requestsWebView, isFalse);
      expect(bookScriptApprovalKey(copy), startsWith('page-events-v1:'));
      expect(copy.legado!.cautions.join(), contains('跳转地址'));
      expect(
        LegadoWebOptions.parse({
          'webView': true,
          'sourceRegex': 'x',
          'overrideUrlRegex': 'y',
        })!.addressPattern,
        isEmpty,
      );
      expect(const LegadoWebOptions('', 0, overrideUrlRegex: '.*').toJson(), {
        'webView': true,
      });
      expect({
        LegadoNeedsDocument.render('/a', '', '', true).key,
        LegadoNeedsDocument.render('/a', '', '', true, sourceRegex: 'x').key,
        LegadoNeedsDocument.render('/a', '', '', true, sourceRegex: 'y').key,
        LegadoNeedsDocument.render(
          '/a',
          '',
          '',
          true,
          overrideUrlRegex: 'x',
        ).key,
        LegadoNeedsDocument.render(
          '/a',
          '',
          '',
          true,
          overrideUrlRegex: 'x',
          delayMs: 150,
        ).key,
      }, hasLength(5));
    },
  );
  test(
    'navigation and resource events are separate and restricted to public site URLs',
    () {
      final base = Uri.https('novels.example', '/read/1');
      final page = LegadoPageDom(
        base,
        html.parse(''),
        {},
        pattern: RegExp(r'https://novels\.example/read/.+$'),
        navigationOnly: true,
      );
      page.observe(html.parseFragment('<img src="/read/2">').children.single);
      for (final path in [
        'https://other.example/read/2',
        'http://novels.example/read/2',
        '/read/2?token=a',
        '/read/2#part',
        '//user@novels.example/read/2',
        'javascript:void(0)',
        '/read/1',
        '/read/a,%7B%7D',
      ]) {
        page.navigate(path);
      }
      expect(
        () => page.navigate('2?page=3'),
        throwsA(
          isA<LegadoResourceMatch>().having(
            (e) => e.url,
            'matched',
            'https://novels.example/read/2?page=3',
          ),
        ),
      );
      final resources = LegadoPageDom(
        base,
        html.parse(''),
        {},
        pattern: RegExp('.*'),
      );
      resources.navigate('2');
    },
  );
}

void main() {
  _webAddressTests();
  test(
    'web fields request separate approval even alongside another capability',
    () {
      final source = _source(
        '/s,{"webView":true}',
        r'a@href@WeBJs:JSON.parse(result)',
      );
      final copy = BookSource.fromJson(source.toJson());
      expect(copy.needsScriptReview, isTrue);
      expect(copy.legado!.usesWebJsRules, isTrue);
      expect(copy.legado!.cautions.join(), contains('选中的字段'));
      expect(bookScriptApprovalKey(copy), startsWith('web-rules-v1:'));
      expect(bookScriptApprovalKey(_source()), startsWith('web-v1:'));
      final fields = _source('/s', r'a@href@webjs:JSON.parse(result)');
      expect(fields.hasLegadoWeb, isTrue);
      expect(
        LegadoRequest.parse(
          fields,
          fields.endpoint,
          '/chapter,{"webView":true}',
        ).web,
        isNull,
      );
    },
  );
  test(
    'URL options may only select complete, declared scripts, never code from a page',
    () {
      BookSource make(String body) => parseBookSourceRecord({
        'bookSourceName': '请求地址',
        'bookSourceUrl': 'https://novels.example',
        'searchUrl':
            "/s?q={{key}},${jsonEncode({'js': "result + '&p=1'", 'bodyJs': body})}",
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': 'a@href',
        },
        'ruleContent': {'content': 'p@text'},
      });
      const script = "result.replace('x','y')";
      final source = make(script);
      expect(source.needsScriptReview, isTrue);
      expect(source.legado!.cautions.join(), contains('调整本站地址'));
      expect(bookScriptApprovalKey(source), startsWith('url-scripts-v1:'));
      final base = source.endpoint;
      final raw = source.legado!.search;
      final request = LegadoRequest.parse(
        source,
        base,
        raw,
        key: 'x',
        rewrite: (code, url) {
          expect(code, "result + '&p=1'");
          expect(url, 'https://novels.example/s?q=x');
          return '$url&p=1';
        },
      );
      expect(request.bodyScript, script);
      expect(request.reference, isNot(contains('replace')));
      expect(request.uri.query, 'q=x&p=1');
      expect(
        LegadoRequest.parse(source, base, request.reference).bodyScript,
        script,
      );
      expect(
        () => LegadoRequest.parse(make('result'), base, request.reference),
        throwsFormatException,
      );
      for (final bad in [
        '//unconfirmed.example/s',
        '/ok,{"method":"POST"}',
        '',
      ]) {
        expect(
          () =>
              LegadoRequest.parse(source, base, raw, rewrite: (_, url) => bad),
          throwsFormatException,
        );
      }
      final injected = LegadoRequest.parse(
        source,
        base,
        '/s,{"js":"untrusted()","bodyJs":"untrusted()"}',
        rewrite: (_, url) => throw StateError('unexpected script'),
      );
      expect(injected.uri.path, '/s');
      expect(injected.reference, isEmpty);
      expect(injected.bodyScript, isEmpty);
      expect(
        declaredLegadoUrlScript(
          make("result + '{{key}}'"),
          'bodyJs',
          "result + '{{key}}'",
        ),
        isFalse,
      );
    },
  );

  test(
    'sourceRegex applies only to chapter rendering and gets a new approval key',
    () {
      BookSource sample(String link) => parseBookSourceRecord({
        'bookSourceName': '资源',
        'bookSourceUrl': 'https://novels.example',
        'searchUrl': '/s,{"webView":true}',
        'ruleToc': {
          'chapterList': 'li',
          'chapterName': 'a@text',
          'chapterUrl': link,
        },
        'ruleContent': {'sourceRegex': r'.*\.txt', 'content': '@js:result'},
      });
      final plain = sample('a@href');
      expect(plain.legado!.chapterResourcePattern, isEmpty);
      final active = sample(r"a@href##$##,{'webView':true}");
      final saved = BookSource.fromJson(active.toJson());
      expect(saved.legado!.chapterResourcePattern, r'.*\.txt');
      expect(saved.legado!.cautions.join(), contains('资源地址'));
      expect(bookScriptApprovalKey(saved), startsWith('chapter-resources-v1:'));
      expect(
        LegadoWebOptions.parse({
          'webView': true,
          'sourceRegex': 'untrusted',
        })!.sourceRegex,
        isEmpty,
      );
    },
  );
  test(
    'page matching ignores links, other origins, credentials and partial addresses',
    () {
      final base = Uri.https('novels.example', '/chapter');
      final page = LegadoPageDom(
        base,
        html.parse(''),
        {},
        pattern: RegExp(r'https://.*/files/.*$'),
      );
      for (final htmlText in [
        '<a href="/files/a">link</a>',
        '<img src="https://external.example/files/a">',
        '<img src="https://a@novels.example/files/a">',
        '<img src="/files/a?token=private">',
        '<link rel="canonical" href="/files/a">',
      ]) {
        page.observe(html.parseFragment(htmlText).children.single);
      }
      expect(
        () => page.observe(
          html.parseFragment('<video src="files/a"></video>').children.single,
        ),
        throwsA(
          isA<LegadoResourceMatch>().having(
            (e) => e.url,
            'match',
            'https://novels.example/files/a',
          ),
        ),
      );
      expect(
        () => page.resource('/files/a'),
        throwsA(isA<LegadoResourceMatch>()),
      );
    },
  );

  final source = _source();
  final base = source.endpoint;
  test(
    'webView calls and ordinary HTTP options have distinct grants and replay keys',
    () {
      final call = _source("@js:java.webView(null,baseUrl,'document.title')");
      expect(call.hasLegadoWeb, isTrue);
      expect(call.legado!.callsWebView, isTrue);
      expect(bookScriptApprovalKey(call), startsWith('page-call-v1:'));
      expect(_source('/s,{"webView":true}').legado!.callsWebView, isFalse);
      expect(_source("@js:java['webView']()").needsScriptReview, isFalse);
      final first = LegadoNeedsDocument.render(
        '/s',
        'html',
        'document.title',
        true,
      );
      final second = LegadoNeedsDocument.render(
        '/s',
        'html',
        'document.title',
        true,
      );
      expect(first.key, second.key);
      expect({
        first.key,
        LegadoNeedsDocument('/s').key,
        LegadoNeedsDocument.render('/s', 'html', '', true).key,
        LegadoNeedsDocument.render('/s', 'changed', 'document.title', true).key,
        LegadoNeedsDocument.render('/s', 'html', 'document.title', false).key,
      }, hasLength(5));
    },
  );
  test('only declared rendering requests require a fresh source approval', () {
    final normal = _source('/s');
    expect(normal.hasLegadoWeb, isFalse);
    expect(
      LegadoRequest.parse(normal, base, '/c,{"webView":true}').web,
      isNull,
    );
    for (final rule in [
      r'''a@href##$##,{'webView':true}''',
      r'''@js:result+",{\"webView\":true}"''',
    ]) {
      final flagged = _source('/s', rule);
      expect(flagged.hasLegadoWeb, isTrue);
      expect(flagged.needsScriptReview, isTrue);
      expect(flagged.legado!.cautions.join(), contains('运行网页脚本'));
      expect(
        bookScriptApprovalKey(flagged),
        isNot(bookDownloadSourceFingerprint(flagged)),
      );
      final restored = BookSource.fromJson(
        jsonDecode(jsonEncode(flagged.toJson())),
      );
      expect(restored.legado!.rules['contentWebJs'], 'document.body.innerHTML');
      expect(bookScriptApprovalKey(restored), bookScriptApprovalKey(flagged));
      expect(
        bookScriptApprovalKey(restored),
        isNot(bookScriptApprovalKey(source)),
      );
    }
  });

  test(
    'legacy webView with Chinese quotation marks leaves quoted data alone',
    () {
      final flagged = _source(
        '/s',
        r"tag.a@href@js:result+',{webView:“true”}'",
      );
      expect(flagged.hasLegadoWeb, isTrue);
      final parsed = LegadoRequest.parse(
        flagged,
        base,
        '/p,{webView:“true”,method:"POST",body:{"text":"“true”"}}',
      );
      expect(parsed.web, isNotNull);
      expect(parsed.json, {'text': '“true”'});
    },
  );

  test('stored POST keeps request identity, script and bounded delay', () {
    LegadoRequest parse(String rule) => LegadoRequest.parse(source, base, rule);
    const data =
        '"method":"POST","body":{"index":7},"headers":{"Accept":"text/html"}';
    final old = parse('/p,{$data}');
    final rendered = parse(
      '/p,{$data,"webView":1,"webViewDelayTime":999999,"webJs":"document.title"}',
    );
    final restored = parse(rendered.reference);
    expect(restored.web?.script, 'document.title');
    expect(restored.web?.delayMs, 10000);
    expect(restored.json, old.json);
    expect(restored.headers, old.headers);
    expect(restored.resourceKey, old.targetKey);
    expect(restored.targetKey, rendered.targetKey);
    expect(restored.resourceKey, isNot(parse('/p').resourceKey));
    Book book(LegadoRequest r) =>
        Book(source.id, BookKind.text, '书名', '', r.uri, request: r.reference);
    expect(book(old).id, Book.fromJson(book(restored).toJson()).id);
    expect(parse('/p,{"webView":false}').web, isNull);
    expect(parse('/p,{"webView":true,"webViewDelayTime":-20}').web?.delayMs, 0);
    expect(
      () => LegadoWebOptions.parse({'webView': true, 'webJs': 'x' * 16385}),
      throwsFormatException,
    );
  });

  test(
    'resources have no authority to change host, port, scheme or credentials',
    () {
      final page = LegadoPageDom(base, html.parse('<main></main>'), {
        'https://novels.example/a': 'ok',
      });
      for (final url in [
        '/',
        '#hash',
        '//else.example/a',
        'http://novels.example/a',
        'https://user@novels.example/a',
        'https://novels.example:444/a',
        'data:text/plain,123',
        'https://[x',
        'file:///path',
      ]) {
        expect(page.resource(url), isNull, reason: url);
      }
      expect(page.resource('/a#hash'), 'ok');
      final limited = LegadoPageDom(base, html.parse(''), {
        for (var i = 0; i < LegadoPageDom.maxResources; i++)
          'https://novels.example/$i': 'fetched',
      });
      expect(limited.resource('/0'), 'fetched');
      expect(limited.resource('/more'), isNull);
      expect(page.call(['load', 0, '/b', null]), isEmpty);
      expect(page.failure, isA<LegadoNeedsDocument>());
      expect(page.call(['load', 0, '/a', null]), isEmpty);
    },
  );

  test(
    'page insertion cannot create cycles or keep mutating after a limit',
    () {
      final doc = html.parse('<main><p></p></main>');
      final page = LegadoPageDom(base, doc, {});
      final p = page.handle(doc.querySelector('p')!);
      expect(
        page.call(['insert', p, page.handle(doc.querySelector('main')!), null]),
        isEmpty,
      );
      expect(page.failure, isFormatException);
      expect(page.call(['putText', p, 'changed', null]), isEmpty);
      expect(doc.querySelector('p')!.text, isEmpty);
    },
  );
}

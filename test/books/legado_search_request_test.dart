import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';
import 'package:zero_player/features/books/data/legado/legado_rules.dart';
import 'package:zero_player/features/books/data/legado/legado_search_session.dart';
import 'package:zero_player/features/books/domain/book.dart';

const _mobile =
    r'''@js:url="https://m.books.example/search.php,{'method':'POST','body':'keyword={{key}}'}";java.ajax(url);url''';

BookSource _source([String search = _mobile]) => parseBookSourceRecord({
  'bookSourceName': '公开书目',
  'bookSourceUrl': 'https://www.books.example',
  'searchUrl': search,
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'ruleContent': {'content': 'p@text'},
});

void main() {
  test('catalog variables and row selectors cannot change the POST envelope', () {
    final source = _source('/find');
    const id = '003+&other=5';
    const label = '标题"},{"method":"GET"},{{key}}';
    final rules = LegadoRules(
      source,
      source.endpoint,
      '',
      variables: {'bid': id},
    );
    final row = {'id': 7, 'name': label};
    LegadoRequest parse(String raw) {
      final result = rules.field(raw, row, single: true);
      return LegadoRequest.parse(source, source.endpoint, result);
    }

    final form = parse(
      r'''/reader,{"method":"POST","body":"bookid=@get:{bid}&chapterid={{$.id}}"}''',
    );
    expect(form.form, {'bookid': id, 'chapterid': '7'});
    final wrapped = parse(
      r'''/reader,{'method':'POST','body':'{"chapterid":{{$.id}},"name":"{{$.name}}","bookid":"@get:{bid}"}'}''',
    );
    expect(wrapped.uri, source.endpoint.resolve('/reader'));
    expect(wrapped.json, {'chapterid': 7, 'name': label, 'bookid': id});
    expect(wrapped.hasRequestHeaders, isFalse);
    expect(
      LegadoRequest.parse(source, wrapped.uri, wrapped.reference).json,
      wrapped.json,
    );
  });

  test(
    'form order, flags, repeated pages and literal templates survive replay',
    () {
      final source = _source('/find');
      const key = '春+秋&sort=2{{page}}<a,b>';
      LegadoRequest parse(String rule) =>
          LegadoRequest.parse(source, source.endpoint, rule, key: key, page: 3);
      final request = parse(
        r'''/find,{method:'POST',body:'keyword={{key}}&page=1&over=&flag&orderby=&page={{page}}'}''',
      );
      expect(request.formFields, [
        ('keyword', key),
        ('page', '1'),
        ('over', ''),
        ('flag', null),
        ('orderby', ''),
        ('page', '3'),
      ]);
      expect(request.simpleForm, isFalse);
      expect(request.reference, contains('page=1&over=&flag&orderby=&page=3'));
      expect(parse(request.reference).targetKey, request.targetKey);
      expect(parse(request.reference).formFields, request.formFields);
      expect(
        parse('/find,{method:"POST",body:"page=3"}').resourceKey,
        isNot(parse('/find,{method:"POST",body:"page=1&page=3"}').resourceKey),
      );
      expect(
        () => parse('/find,{method:"POST",body:"${'q=x&' * 40}q={{key}}"}'),
        throwsFormatException,
      );
    },
  );

  test('GBK and explicitly escaped expressions bind exactly once', () {
    final source = _source('/find');
    final req = LegadoRequest.parse(
      source,
      source.endpoint,
      r'''/find,{method:'POST',charset:'gbk',body:'s= &s={{java.encodeURI(key)}}&q={{encodeURIComponent(key.slice(1))}}'}''',
      key: '书+&春',
      evaluate: (code) {
        expect(code, 'encodeURIComponent(key.slice(1))');
        return '%2B%26';
      },
    );
    expect(req.formFields, [('s', ' '), ('s', '书+&春'), ('q', '+&')]);
    expect(req.reference, contains('s=%20&s=%CA%E9%2B%26%B4%BA&q=%2B%26'));
    expect(
      LegadoRequest.parse(source, source.endpoint, req.reference).formFields,
      req.formFields,
    );
  });

  test('a JSON expression runs once, its values are never parsed as code', () {
    final source = _source('/find');
    final value = [
      {'text': '{{page}}<a,b>{{key}}', 'page': 3},
    ];
    final req = LegadoRequest.parse(
      source,
      source.endpoint,
      r'''/find,{method:"POST",body:"{{JSON.stringify([{text:key,page:page}])}}"}''',
      page: 3,
      evaluate: (code) {
        expect(code, 'JSON.stringify([{text:key,page:page}])');
        return jsonEncode(value);
      },
    );
    expect(req.json, value);
    final saved = LegadoRequest.parse(
      source,
      source.endpoint,
      req.reference,
      evaluate: (_) => fail('evaluated data'),
    );
    expect(saved.json, value);
    expect(saved.targetKey, req.targetKey);
    expect(
      () => LegadoRequest.parse(
        source,
        source.endpoint,
        r'''/find,{method:"POST",body:"{{JSON.stringify(key)}}"}''',
        evaluate: (_) => jsonEncode('q=bad'),
      ),
      throwsFormatException,
    );
  });

  test('mixed raw Chinese and escaped fields survive GB2312 POST replay', () {
    final source = _source('/s,{"webView":true}');
    final request = LegadoRequest.parse(
      source,
      source.endpoint,
      r'''/s,{method:"POST",charset:"gb2312",body:"type=articlename&s=我的&分类=%CE%D2的&ratio=100%&q={{key}}",webView:true}''',
      key: '三国+&x=1',
    );
    expect(request.form, {
      'type': 'articlename',
      's': '我的',
      '分类': '我的',
      'ratio': '100%',
      'q': '三国+&x=1',
    });
    expect(request.reference, contains('s=%CE%D2%B5%C4'));
    expect(
      LegadoRequest.parse(source, source.endpoint, request.reference).form,
      request.form,
    );
    final unicode = LegadoRequest.parse(
      source,
      source.endpoint,
      r'''/s,{method:"POST",body:"name=春+%E5%A4%A9&q={{key}}"}''',
      key: '日月',
    );
    expect(unicode.form, {'name': '春 天', 'q': '日月'});
  });

  test('bare key is data and only unquoted page placeholders are numbers', () {
    final source = _source('/q');
    const keyword = '春"&秋+}, "page":90';
    const options =
        r'''/v1/search/do_search,{"method":"POST","body":{"keyword":{{key}},"page_index":{{page}},"page_size":20,"quoted":"{{page}}","range":[{{(page-1)*20}},{{page+1}}]}}''';
    final request = LegadoRequest.parse(
      source,
      source.endpoint,
      options,
      key: keyword,
      page: 3,
    );
    expect(request.json, {
      'keyword': keyword,
      'page_index': 3,
      'page_size': 20,
      'quoted': '3',
      'range': [40, 4],
    });
    final stored = LegadoRequest.parse(
      source,
      source.endpoint,
      request.reference,
    );
    expect(stored.json, request.json);
    final encoded = LegadoRequest.parse(
      source,
      source.endpoint,
      '/q,${jsonEncode({'method': 'POST', 'body': r'{"query":{{key}},"page":{{page}}}'})}',
      key: keyword,
      page: 4,
    );
    expect(encoded.json, {'query': keyword, 'page': 4});
  });

  test(
    'page arithmetic survives form parsing, headers stay on the declared site',
    () {
      final source = _source('/q');
      final request = LegadoRequest.parse(
        source,
        source.endpoint,
        r'''/search,{method:'POST',charset:'gbk',body:'q={{key}}&page={{page+1}}&sort=a+b',headers:{'Referer':'{{baseUrl}}','Origin':'{{source.getKey()}}','Cookie':'discard','Authorization':'discard'}}''',
        key: '书 & 册',
        page: 3,
      );
      expect(request.form, {'q': '书 & 册', 'page': '4', 'sort': 'a b'});
      expect(request.headers, {
        'Referer': 'https://www.books.example/',
        'Origin': 'https://www.books.example',
      });
      expect(
        LegadoRequest.parse(source, source.endpoint, request.reference).form,
        request.form,
      );
      expect(
        legadoHeaders({
          'Referer': 'https://outside.example/{{baseUrl}}',
          'Origin': 'https://outside.example',
        }, source.endpoint),
        isEmpty,
      );
    },
  );

  test(
    'search approval cannot expand the host, path, redirect or scheme',
    () async {
      final source = _source();
      final session = LegadoSearchSession(source, (_) {});
      expect(source.toJson(), isNot(contains('reviewedScriptSearch')));
      expect(
        source.alternateLegadoSearch.toString(),
        'https://m.books.example/search.php',
      );
      for (final value in [
        'https://outside.example/search.php',
        'https://m.books.example/search-other.php',
        'https://m.books.example/search.php/../account',
        'https://api.books.example/search.php',
        'https://m.books.example:444/search.php',
        'https://m.books.example@outside.example/search.php',
        'file:///search.php',
      ]) {
        expect(
          () => session.parse(value, '书', 1),
          throwsFormatException,
          reason: value,
        );
      }
      expect(
        () => source.resolve(
          source.endpoint,
          'https://m.books.example/search.php',
        ),
        throwsFormatException,
      );
      expect(
        _source(
          _mobile.replaceFirst('m.books.example', 'm.unrelated.example'),
        ).alternateLegadoSearch,
        isNull,
      );
      expect(
        _source(
          _mobile.replaceFirst('m.books.example', 'other.books.example'),
        ).alternateLegadoSearch,
        isNull,
      );
    },
  );

  test(
    'one authorized form, no credentials, no stale consent or shared response',
    () async {
      final source = _source();
      var allowed = true;
      var count = 0;
      void authorize(BookSource site) {
        if (!allowed) throw const FormatException('已停用');
      }

      Future<Document> fetch(BookSource site) async {
        count++;
        return Document(site.endpoint, utf8.encode('ok'));
      }

      const address =
          r'''https://m.books.example/search.php,{method:'POST',body:'q={{key}}'}''';
      final session = LegadoSearchSession(source, authorize);
      final request = session.parse(address, '春', 1);
      await expectLater(
        LegadoSearchSession(source, null).load(request, fetch, helper: true),
        throwsFormatException,
      );
      final secret = session.parse(
        r'''/q,{method:'POST',body:{params:{password:'discard'}}}''',
        '',
        1,
      );
      await expectLater(
        session.load(secret, fetch, helper: true),
        throwsFormatException,
      );
      for (final body in [
        [
          {
            'nested': {'session': 'discard'},
          },
        ],
        'q=1&%74oken=discard&q=2',
      ]) {
        final rule = '/q,${jsonEncode({'method': 'POST', 'body': body})}';
        await expectLater(
          session.load(session.parse(rule, '', 1), fetch, helper: true),
          throwsFormatException,
        );
      }
      expect(count, 0);
      expect((await session.load(request, fetch, helper: true)).text, 'ok');
      expect((await session.load(request, fetch, helper: false)).text, 'ok');
      expect(count, 1);
      await expectLater(
        session.load(session.parse(address, '秋', 1), fetch, helper: true),
        throwsFormatException,
      );
      allowed = false;
      await expectLater(
        session.load(request, fetch, helper: true),
        throwsFormatException,
      );
      expect(count, 1);
      allowed = true;
      await LegadoSearchSession(
        source,
        authorize,
      ).load(request, fetch, helper: true);
      expect(count, 2);
      final simple = LegadoSearchSession(_source('/s?q={{key}}'), authorize);
      await expectLater(
        simple.load(
          simple.parse('/s,{"method":"POST"}', '', 1),
          fetch,
          helper: true,
        ),
        throwsFormatException,
      );
      expect(count, 2);
    },
  );
}

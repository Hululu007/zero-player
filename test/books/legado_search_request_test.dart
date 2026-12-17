import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';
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

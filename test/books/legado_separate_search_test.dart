import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';
import 'package:zero_player/features/books/data/legado/legado_search_session.dart';
import 'package:zero_player/features/books/domain/book.dart';

const _search = 'https://index.example/search/{{key}}/{{page}}';
BookSource _source(
  String search, {
  String endpoint = 'https://novels.example',
}) => parseBookSourceRecord({
  'bookSourceName': '专用搜索',
  'bookSourceUrl': endpoint,
  'header': {
    'Referer': 'https://novels.example/',
    'Origin': 'https://novels.example',
  },
  'searchUrl': search,
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'ruleToc': {'chapterList': 'a', 'chapterName': 'text', 'chapterUrl': 'href'},
  'ruleContent': {'content': 'p@text'},
}, stageSearchSites: true);

void main() {
  test(
    'approved path substitution is scoped to this request and this session',
    () async {
      final source = _source(_search);
      final restored = BookSource.fromJson(
        jsonDecode(jsonEncode(source.toJson())),
      );
      expect(restored.endpoint.host, 'novels.example');
      expect(restored.needsScriptReview, isTrue);
      expect(restored.declaredLegadoSearch!.host, 'index.example');
      expect(
        bookScriptApprovalKey(restored),
        isNot(bookDownloadSourceFingerprint(source)),
      );
      expect(bookScriptApprovalKey(restored), bookScriptApprovalKey(source));
      final session = LegadoSearchSession(restored, (_) {});
      final request = session.parse(_search, '春 & 秋', 2);
      expect(request.uri.pathSegments, ['search', '春 & 秋', '2']);
      expect(request.headers, isEmpty);
      expect(() => source.requestTarget(request.uri), throwsFormatException);
      for (final other in [
        'https://index.example/wrong',
        'https://index.example:444/search/{{key}}/{{page}}',
        'https://index.example/search/{{key}}/99',
        'https://unknown.example/search/{{key}}/{{page}}',
      ]) {
        expect(
          () => session.parse(other, '春', 1),
          throwsFormatException,
          reason: other,
        );
      }
      for (final term in ['..', '/next', 'bad\\key']) {
        expect(() => session.parse(_search, term, 2), throwsFormatException);
      }
      var count = 0;
      Future<Document> fetch(BookSource site) async {
        count++;
        expect(site.endpoint.host, 'index.example');
        return Document(request.uri, utf8.encode('ok'));
      }

      await expectLater(
        session.load(request, fetch, helper: true),
        throwsFormatException,
      );
      await expectLater(
        LegadoSearchSession(source, (_) {}).load(request, fetch, helper: false),
        throwsFormatException,
      );
      expect(count, 0);
      expect((await session.load(request, fetch, helper: false)).text, 'ok');
      expect(count, 1);
    },
  );

  test(
    'redirects, credential fields, missing or revoked review do not produce results',
    () async {
      const rule = 'https://index.example:443/find?q={{key}}';
      final source = _source(rule);
      var count = 0;
      Future<Document> fetch(BookSource site) async {
        count++;
        return Document(
          site.endpoint.resolve('/redirect'),
          utf8.encode('unexpected'),
        );
      }

      final denied = LegadoSearchSession(source, null);
      await expectLater(
        denied.load(denied.parse(rule, '书', 1), fetch, helper: false),
        throwsFormatException,
      );
      var allowed = true;
      final session = LegadoSearchSession(source, (_) {
        if (!allowed) throw const FormatException('关闭');
      });
      for (final unsafe in [
        '$rule&password=xyz',
        '$rule&cookie=abc',
        '$rule,{"method":"POST","body":{"api_key":"abc"}}',
      ]) {
        await expectLater(
          session.load(session.parse(unsafe, '书', 1), fetch, helper: false),
          throwsFormatException,
        );
      }
      expect(count, 0);
      final request = session.parse(rule, '书', 1);
      await expectLater(
        session.load(request, fetch, helper: false),
        throwsFormatException,
      );
      expect(count, 1);
      await expectLater(
        session.load(request, (site) async {
          allowed = false;
          return Document(request.uri, utf8.encode('ignored'));
        }, helper: false),
        throwsFormatException,
      );
    },
  );

  test(
    'source labels only recover when the public URL confirms the exact domain',
    () {
      final source = _source(
        'https://novels.example/q?k={{key}}',
        endpoint: 'https://novels.example已整理',
      );
      expect(source.endpoint.host, 'novels.example');
      expect(source.id, isNot(_source('/q?k={{key}}').id));
      for (final address in [
        'https://novels.example@attacker.example',
        'https://127.0.0.1/',
        'https://other.example已整理',
      ]) {
        expect(
          () =>
              _source('https://novels.example/q?k={{key}}', endpoint: address),
          throwsFormatException,
        );
      }
      for (final target in [
        'https://{{key}}.index.example/q',
        'https://private.local/search?q={{key}}',
        'http://127.0.0.1/search?q={{key}}',
        'https://index.example:9090/search?q={{key}}',
        'https://u@index.example/search?q={{key}}',
      ]) {
        expect(() => _source(target), throwsFormatException, reason: target);
      }
    },
  );

  test(
    'legacy request syntax keeps query values separate from method and options',
    () {
      final source = _source('/q?k={{key}}');
      LegadoRequest parse(String rule, [String key = '三国 &x=1']) =>
          LegadoRequest.parse(source, source.endpoint, rule, key: key);
      expect(parse('/q?k={{key}},{"charset":""}').uri.queryParameters, {
        'k': '三国 &x=1',
      });
      expect(
        parse('/q?k={{key}},<\n "charset":"gb2312"\n>', '三国').uri.query,
        'k=%C8%FD%B9%FA',
      );
      expect(parse('/q?k={{key}}{"method":"POST"}').form, isEmpty);
      expect(
        parse(
          '/q?k={{key}},{"body":"id"="search-form"}',
        ).uri.queryParameters['k'],
        '三国 &x=1',
      );
      expect(
        parse(
          '/q,{"method":"POST";"body":"t=art&&\nq={{key}}&s=one;two"}',
        ).form,
        {'t': 'art', 'q': '三国 &x=1', 's': 'one;two'},
      );
      expect(
        () => parse('/q,{"method":"POST","body":"id"="x"}'),
        throwsFormatException,
      );
      expect(
        parse('/q?k={{key}},{"charset":"escape"}', '三 &🙂').uri.queryParameters,
        {'k': '%u4e09%20%26%ud83d%ude42'},
      );
      final post = parse(
        '/q,{"method":"POST","charset":"escape","body":"q={{key}}"}',
        '三国',
      );
      expect(post.form, {'q': '%u4e09%u56fd'});
      expect(parse(post.reference).form, post.form);
    },
  );
}

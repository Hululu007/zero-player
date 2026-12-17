import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/legado_source_fingerprint.dart';

BookSource _source(Object header, {int type = 0}) => parseBookSourceRecord({
  'bookSourceName': '正文规则',
  'bookSourceUrl': 'https://catalogue.fixture.example/',
  'bookSourceType': type,
  'searchUrl': '/search?q={{key}}',
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'header': header,
  'ruleContent': {'content': 'p@text'},
});

void main() {
  const code = 'JSON.stringify({"User-Agent":"Book/1"})';
  test(
    'scripted headers stay inert during import and bind approval to the revision',
    () {
      final source = _source('  <JS>\n$code\n</Js>');
      final copy = BookSource.fromJson(source.toJson());
      expect(copy.legado!.headerScript, code);
      expect(copy.legado!.headers, isEmpty);
      expect(copy.needsScriptReview, isTrue);
      expect(bookScriptApprovalKey(copy), startsWith('headers-v1:'));
      expect(
        bookScriptApprovalKey(copy),
        bookScriptApprovalKey(_source('@js:$code')),
      );
      final other = _source('@js:({"Accept":"text/plain"})');
      expect(source.id, other.id);
      expect(
        legadoSourceFingerprint(source.legado!),
        legadoSourceFingerprint(other.legado!),
      );
      expect(bookScriptApprovalKey(copy), isNot(bookScriptApprovalKey(other)));
      expect(_source('@js:$code', type: 2).legado!.headerScript, isEmpty);
    },
  );

  test(
    'skipped scripts do not put login or device header literals in exports',
    () {
      for (final name in [
        'Authorization',
        'Cookie',
        'X-App-Token',
        'Device_Id',
        'Q-GUID',
        'sign',
      ]) {
        final source = _source('@js:JSON.stringify({"$name":"discard-value"})');
        expect(source.legado!.headerScript, isEmpty);
        expect(jsonEncode(source.toJson()), isNot(contains('discard-value')));
        expect(
          BookSource.fromJson(source.toJson()).legado!.cautions.join(),
          contains('已忽略'),
        );
      }
      expect(_source('<js>invalid').legado!.skippedHeader, isTrue);
      expect(_source('@js:${'x' * 65537}').legado!.skippedHeader, isTrue);
    },
  );

  test(
    'text feeds import header code while ordinary JSON headers remain static',
    () {
      final feed = parseBookSourceRecord({
        'sourceName': '读书通讯',
        'sourceUrl': 'https://catalogue.fixture.example/home',
        'header': '@js:$code',
        'ruleArticles': 'li',
        'ruleTitle': 'a@text',
        'ruleLink': 'a@href',
      });
      expect(feed.isLegadoTextFeed, isTrue);
      expect(feed.legado!.headerScript, code);
      expect(feed.needsScriptReview, isTrue);
      final source = _source({
        'Referer': '{{baseUrl}}',
        'User-Agent': 'Reader/1',
        'Authorization': 'discard',
      });
      expect(source.legado!.headerScript, isEmpty);
      expect(source.needsScriptReview, isFalse);
      expect(source.legado!.headers, {
        'Referer': 'https://catalogue.fixture.example/',
        'User-Agent': 'Reader/1',
      });
      expect(jsonEncode(source.toJson()), isNot(contains('discard')));
    },
  );

  test(
    'source headers never change the identity of stored request options',
    () {
      final s = _source('@js:$code');
      final request = LegadoRequest.parse(
        s,
        s.endpoint,
        '/book,{"headers":{"Accept":"text/html"}}',
      );
      final original = request.reference;
      expect(
        request.withSourceHeaders({
          'Accept': 'text/plain',
          'User-Agent': 'Reader/2',
        }),
        {'Accept': 'text/html', 'User-Agent': 'Reader/2'},
      );
      expect(request.reference, original);
      expect(original, isNot(contains('Reader/2')));
      expect(request.headers, {'Accept': 'text/html'});
    },
  );
}

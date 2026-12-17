import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_request.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/legado_reading_queries.dart';

BookSource _source([String? rule]) => parseBookSourceRecord({
  'bookSourceName': '公开查询',
  'bookSourceUrl': 'https://book.example.org/',
  'searchUrl': r'/find,{"method":"POST","body":"keyword={{key}}"}',
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'ruleBookInfo': {
    'lastChapter':
        r'''https://book.example.org/apiv1/book/chapter,{'method':'POST','body':'bid={{$.id}}'}<js>java.ajax(result)</js>$.data[-1].title''',
  },
  'ruleToc': {
    'chapterList': 'li',
    'chapterName': 'a@text',
    'chapterUrl': 'a@href',
  },
  'ruleContent': {
    'content':
        rule ??
        r'''<js>
    let path = "novelsearch/chapter/transcode.html,";
    let option={"method":"POST","body":"siteid=3&bid=42&cid=76"};
    java.ajax(String(source.bookSourceUrl+path+JSON.stringify(option)))
 </js>$.info''',
  },
});

void main() {
  test(
    'archived JSON API uses the same numeric form for latest and directory',
    () async {
      final archive = await File(
        'assets/catalogs/books/legado/catalog.json.bz2',
      ).readAsBytes();
      final records =
          jsonDecode(
                utf8.decode(BZip2Decoder().decodeBytes(archive)),
              )['records']
              as List;
      final row = records.whereType<Map>().firstWhere(
        (r) =>
            r['bookSourceUrl'] == 'https://api-new.iqingguo.com/' &&
            jsonEncode(r['ruleBookInfo']).contains('java.ajax(result)'),
      );
      final imported = parseBookSourceRecord(row);
      final info = row['ruleBookInfo'] as Map;
      LegadoRequest query(String rule, String id) => LegadoRequest.parse(
        imported,
        imported.endpoint,
        rule.replaceAll(r'{{$.id}}', id),
      );
      final latest = query(
        (info['lastChapter'] as String).split('<js>').first,
        '7',
      );
      final toc = info['tocUrl'] as String;
      expect(imported.readingQueries.paths, contains('/apiv1/book/chapter'));
      expect(latest.form, {'bid': '7'});
      expect(latest.targetKey, query(toc, '7').targetKey);
      expect(latest.targetKey, isNot(query(toc, '8').targetKey));
      final custom = query(
        toc.replaceFirst(
          '{',
          '''{'headers':{'X-Requested-With':'XMLHttpRequest'},''',
        ),
        '7',
      );
      expect(custom.hasRequestHeaders, isTrue);
      expect(latest.targetKey, isNot(custom.targetKey));
      expect(latest.hasRequestHeaders, isFalse);
    },
  );
  final source = _source();
  final site = source.endpoint;
  final plan = source.readingQueries;
  const scope = LegadoQueryScope.content;
  const path = '/novelsearch/chapter/transcode.html';
  const body = {'siteid': '3', 'bid': '42', 'cid': '76'};
  test('declares fixed reader paths only for matching rules and scopes', () {
    expect(plan.paths, ['/apiv1/book/chapter', path]);
    expect(plan.accepts(scope, site, site.resolve(path), body), isTrue);
    expect(
      plan.accepts(
        LegadoQueryScope.details,
        site,
        site.resolve('/apiv1/book/chapter'),
        {'bid': 7},
      ),
      isTrue,
    );
    expect(
      plan.accepts(scope, site, site.resolve('/apiv1/book/chapter'), {
        'bid': 7,
      }),
      isFalse,
    );
    expect(
      plan.accepts(LegadoQueryScope.toc, site, site.resolve(path), body),
      isFalse,
    );
    expect(
      BookSource.fromJson(source.toJson()).readingQueries.paths,
      plan.paths,
    );
    for (final url in [
      '/api/reader_js.php',
      'https://book.example.org/api/reader_js.php',
      'http://book.example.org/api/reader_js.php',
    ]) {
      final rewritten = _source(
        '''@js:java.post("$url","articleid=8&chapterid=1&pid=1",{}).body()''',
      );
      expect(rewritten.readingQueries.paths, contains('/api/reader_js.php'));
    }
  });

  test(
    'dynamic and offsite addresses, membership actions and login calls cannot declare a query',
    () {
      for (final expression in [
        'result',
        '"/api/"+result',
        '"//another.example.org/book/info"',
        '"https://other.example.org/api/reader_js.php"',
        '"https://book.example.org:8443/api/reader_js.php"',
        '"/book/delete"',
        '"/account/chapter"',
        '"/pay/order"',
        '"/user/reader"',
        '"/bookcase/book/info"',
        '"/book/../reader"',
        '"/api/reader?login=1"',
        '"/api/report/reader"',
        '"/chapter/buy"',
        '"/chapter/subscribe"',
      ]) {
        final rejected = _source(
          '''@js:java.post($expression,"bid=1",{}).body()''',
        );
        expect(rejected.readingQueries.paths, [
          '/apiv1/book/chapter',
        ], reason: expression);
      }
      expect(
        _source(
          r'''@js:java.ajax("/api/reader_js.php")''',
        ).readingQueries.paths,
        ['/apiv1/book/chapter'],
      );
    },
  );

  test(
    'requires numeric identifiers, rejects credentials, actions and disguised locations',
    () {
      bool ok(Map<String, Object?> fields, [String target = path]) =>
          plan.accepts(scope, site, site.resolve(target), fields);
      expect(ok({'book_id': 7, 'chapterId': '0004', 'pageSize': 150}), isTrue);
      for (final fields in <Map<String, Object?>>[
        {},
        {'page': 2},
        {'id': '7&action=buy'},
        {'articleid': '7\n'},
        {'bid': -2},
        {'id': true},
        {'id': 1.2},
        {'id': null},
        {
          'id': {'bid': 2},
        },
        {
          'cid': [7],
        },
        {'id': '123456789012345678901'},
        {'id': 1, 'token': 'abc'},
        {'id': 1, 'action': 'read'},
        {'id': 1, 'pageSize': 9999},
        {'bookId': 1, 'book_id': 2},
        {'cid': 1, 'user_id': 7},
      ]) {
        expect(ok(fields), isFalse, reason: '$fields');
      }
      for (final target in [
        '$path?token=x',
        '$path#fragment',
        'http://book.example.org$path',
        'https://reader.example.org$path',
        'https://name@book.example.org$path',
        'https://book.example.org:8443$path',
        '/undeclared/chapter',
      ]) {
        expect(ok(body, target), isFalse, reason: target);
      }
    },
  );
}

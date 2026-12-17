import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';

BookSource _source({String? url, String list = 'h1', String title = 'text'}) =>
    parseBookSourceRecord({
      'bookSourceName': '单页文集',
      'bookSourceUrl': 'https://pages.example.org/',
      'searchUrl': '/find?q={{key}}',
      'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
      'ruleToc': {
        'chapterList': list,
        'chapterName': title,
        'chapterUrl': ?url,
      },
      'ruleContent': {'content': 'article@text'},
    });

Future<LegadoPage> _page(
  BookSource source,
  String html, {
  String path = '/entry',
  String address = '',
  int page = 1,
  String request = '',
}) async {
  final base = source.endpoint.resolve('/entry');
  return runLegadoJob(
    LegadoJob(
      source,
      source.endpoint.resolve(path),
      LegadoOperation.toc,
      input: html,
      page: page,
      address: address,
      book: Book(source.id, BookKind.text, '春秋', '', base, request: request),
    ),
    CancellationToken(),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'archived headings produce chapters on their own catalogue pages',
    () async {
      final file = await File(
        'assets/catalogs/books/legado/catalog.json.bz2',
      ).readAsBytes();
      final records =
          jsonDecode(utf8.decode(BZip2Decoder().decodeBytes(file)))['records']
              as List;
      final row = records.whereType<Map>().firstWhere(
        (r) =>
            r['bookSourceUrl'] == 'http://www.daizhige.org' &&
            r['ruleToc'] is Map &&
            r['ruleToc']['chapterList'] == 'h3',
      );
      final site = parseBookSourceRecord(row);
      final first = await _page(site, '<h3>卷一</h3><a href="/two">下一页</a>');
      expect(first.chapters.single.title, '卷一');
      expect(first.chapters.single.uri.path, '/entry');
      expect(first.links.single, endsWith('/two'));
      final second = await _page(site, '<h3>卷二</h3>', path: '/two', page: 2);
      expect(second.chapters.single.uri.path, '/two');
      expect(first.chapters.single.id, isNot(second.chapters.single.id));
    },
  );
  test(
    'a chapter reopens the exact page request, never a previous redirected form',
    () async {
      final source = _source();
      const root =
          r'''https://pages.example.org/entry,{"method":"POST","body":"bid=1"}''';
      const next =
          r'''https://pages.example.org/toc,{"method":"POST","body":"bid=2"}''';
      const html = '<h1>第一回</h1>';
      final initial = await _page(source, html, request: root);
      expect(initial.chapters.single.request, root);
      final explicit = await _page(
        source,
        html,
        request: root,
        path: '/toc',
        address: next,
      );
      expect(explicit.chapters.single.request, next);
      final wholePage = await _page(
        _source(list: ''),
        html,
        request: root,
        path: '/toc',
        address: next,
      );
      expect(wholePage.chapters.single.request, next);
      expect(wholePage.chapters.single.title, '春秋');
      expect(explicit.chapters.single.uri.path, '/toc');
      final redirected = await _page(
        source,
        html,
        request: root,
        path: '/moved',
        address: next,
      );
      expect(redirected.chapters.single.uri.path, '/moved');
      expect(redirected.chapters.single.request, isEmpty);
    },
  );
  test(
    'an empty link is distinct from an invalid, unsafe or explicit target',
    () async {
      const html = '<h1>正文</h1>';
      final empty = await _page(_source(url: 'a@href'), html);
      expect(empty.chapters.single.uri.path, '/entry');
      for (final href in [
        'javascript:void(0)',
        '//other.example.org/path',
        'http://127.0.0.1/private',
        '#placeholder',
      ]) {
        final invalid = await _page(
          _source(url: 'a@href'),
          '<h1><a href="$href">正文</a></h1>',
        );
        expect(invalid.chapters, isEmpty, reason: href);
      }
      for (final rule in ['href', null]) {
        final links = await _page(
          _source(list: 'a', url: rule),
          '<a href="/one">正文</a>',
        );
        expect(links.chapters.single.uri.path, '/one');
      }
    },
  );
  test(
    'non-HTML chapter names on the page use the same request and normal duplicate ordering',
    () async {
      const response = '{"chapters":[{"title":"甲"},{"title":"乙"}]}';
      final json = await _page(
        _source(list: r'$.chapters[*]', title: r'$.title'),
        response,
      );
      expect(json.chapters.single.title, '乙');
      expect(json.chapters.single.uri.path, '/entry');
      final reverse = await _page(
        _source(list: r'-$.chapters[*]', title: r'$.title'),
        response,
      );
      expect(reverse.chapters.single.title, '甲');
    },
  );
}

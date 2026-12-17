import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/document_client.dart';
import 'package:zero_player/core/network/media_http_client.dart';
import 'package:zero_player/features/books/data/book_client.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_ajax_batch.dart';
import 'package:zero_player/features/books/data/legado/legado_memory.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/data/legado/legado_search_session.dart';
import 'package:zero_player/features/books/domain/book.dart';

import '../../test_support/publication_catalogue_fixture.dart';

BookSource _source({String script = '/search', String prefix = ''}) =>
    parseBookSourceRecord({
      'bookSourceName': '跳转目录',
      'bookSourceUrl': 'https://catalogue.fixture.example',
      'searchUrl': script,
      'ruleToc': {
        'chapterList': '${prefix}li a',
        'chapterName': 'text',
        'chapterUrl': 'href',
        'nextTocUrl': '#next@href',
      },
      'ruleContent': {'content': 'p@text', 'nextContentUrl': '.next@href'},
    });

void main() {
  test(
    'ajaxAll validates the entire list before transfer and cancels the other workers',
    () async {
      final source = _source(script: '@js:java.ajaxAll(["/a"])');
      expect(source.needsScriptReview, isTrue);
      expect(bookScriptApprovalKey(source), startsWith('ajax-all-v1:'));
      final job = LegadoJob(source, source.endpoint, LegadoOperation.books);
      final token = CancellationToken();
      final active = <CancellationToken>[];
      final docs = <String, String>{};
      Future<void> load(List<String> urls) => LegadoAjaxBatch().load(
        job,
        urls,
        docs,
        token,
        approved: (uri) => uri.path != '/blocked',
        guard: null,
        fetch: (request, remaining, child) async {
          active.add(child);
          final ready = Completer<void>();
          final unlink = child.listen(ready.complete);
          try {
            await ready.future;
            child.check();
            return Document(request.uri, const []);
          } finally {
            unlink();
          }
        },
      );
      for (final target in [
        '/blocked',
        'https://wrong.example/q',
        '/send,{"method":"POST","body":"q=test"}',
      ]) {
        await expectLater(load(['/ok', target]), throwsFormatException);
        expect(active, isEmpty);
      }
      await expectLater(
        load(List.generate(21, (i) => '/$i')),
        throwsFormatException,
      );
      expect(active, isEmpty);
      final pending = load(['/a', '/b', '/c', '/d']);
      expect(active, hasLength(3));
      token.cancel();
      await expectLater(pending, throwsA(isA<RequestCancelled>()));
      expect(active, hasLength(3));
      expect(active.every((t) => t.isCancelled), isTrue);
      expect(docs, isEmpty);
    },
  );

  test(
    'POST redirect capture is opt-in, never follows or resends the form',
    () async {
      final uri = _source().endpoint.resolve('/search');
      var status = 302;
      final sent = <String>[];
      await withPublicationCatalogue(
        (site) async {
          final http = MediaHttpClient();
          try {
            final client = DocumentClient(http);
            const data = {'q': '春秋'};
            await expectLater(
              client.postForm(uri, data),
              throwsA(isA<RemoteFailure>()),
            );
            for (final code in [301, 302, 303]) {
              status = code;
              final response = await client.postJson(
                uri,
                data,
                captureRedirect: true,
              );
              expect(response.statusCode, code);
              expect(response.location, '/result?searchid=1');
              expect(response.bytes, isEmpty);
            }
            status = 307;
            await expectLater(
              client.postForm(uri, data, captureRedirect: true),
              throwsA(isA<RemoteFailure>()),
            );
            expect(sent, List.filled(5, 'POST /search'));
          } finally {
            http.close();
          }
        },
        respond: (req) async {
          sent.add('${req.method} ${req.uri}');
          await req.drain<void>();
          req.response.statusCode = status;
          req.response.headers.set(
            HttpHeaders.locationHeader,
            '/result?searchid=1',
          );
          req.response.write('discard');
          await req.response.close();
        },
      );
    },
  );

  test('paging with list writes is reviewed independently of row fields', () {
    BookSource example(String list, {String? address}) =>
        parseBookSourceRecord({
          'bookSourceName': '分页',
          'bookSourceUrl': 'https://catalogue.fixture.example',
          'searchUrl': '/search?q={{key}}&page={{page}}',
          if (address != null)
            'exploreUrl': [
              {'title': '发现', 'url': address},
            ],
          'ruleSearch': {
            'bookList': list,
            'name': 'a@text@js:java.put("title",result)',
            'bookUrl': 'a@href',
          },
          'ruleContent': {'content': 'p@text'},
        });
    expect(example('li').needsScriptReview, isFalse);
    final search = example('li@put:{offset:#offset@text}');
    expect(search.legado!.sharesSearch, isTrue);
    final explore = example('li', address: '/rank?p={{java.put("page",page)}}');
    expect(explore.legado!.sharesExplore, isTrue);
    for (final source in [search, explore]) {
      expect(source.needsScriptReview, isTrue);
      expect(bookScriptApprovalKey(source), startsWith('listing-pages-v1:'));
      expect(
        bookScriptApprovalKey(BookSource.fromJson(source.toJson())),
        bookScriptApprovalKey(source),
      );
    }
  });

  _postResponseTests();

  test('response and shared state declarations require a new review', () {
    expect(_source(script: '@js:java.get("q")').needsScriptReview, isFalse);
    for (final script in [
      'java.head("/jump",{})',
      'java.get("/jump",{})',
      'java.connect("/start")',
      'source.getVariable()',
      'source.setVariable(null)',
      'java.put("url","/search");"/p"+page',
    ]) {
      final source = _source(script: '@js:$script');
      expect(source.hasLegadoHelpers, isTrue, reason: script);
      expect(source.needsScriptReview, isTrue);
      expect(bookScriptApprovalKey(source), startsWith('helpers-v1:'));
      expect(
        bookScriptApprovalKey(BookSource.fromJson(source.toJson())),
        bookScriptApprovalKey(source),
      );
    }
  });

  test(
    'a single-hop GET or HEAD never follows a redirect or retries a failure',
    () async {
      final source = _source();
      final uri = source.endpoint.resolve('/probe');
      final methods = <String>[];
      await withPublicationCatalogue(
        (site) async {
          final http = MediaHttpClient();
          try {
            final network = DocumentClient(http);
            for (final method in DocumentProbe.values) {
              final doc = await network.get(uri, probe: method);
              expect(doc.uri, uri);
              expect(doc.statusCode, 302);
              expect(doc.location, '/result');
              expect(doc.text, method == DocumentProbe.head ? '' : 'moved');
            }
            expect(methods, ['GET', 'HEAD']);
            final denied = await network.get(
              uri.resolve('/fail'),
              probe: DocumentProbe.get,
            );
            expect(denied.statusCode, 503);
            expect(denied.text, 'later');
            expect(methods, hasLength(3));
            final normal = await network.get(uri);
            expect(normal.uri.path, '/result');
            expect(normal.text, 'final');
            expect(methods, hasLength(5));
            final token = CancellationToken()..cancel();
            await expectLater(
              network.get(uri, cancellation: token, probe: DocumentProbe.head),
              throwsA(
                isA<RemoteFailure>().having(
                  (e) => e.kind,
                  'kind',
                  FailureKind.cancelled,
                ),
              ),
            );
            expect(methods, hasLength(5));
          } finally {
            http.close();
          }
        },
        respond: (request) async {
          methods.add(request.method);
          final res = request.response;
          switch (request.uri.path) {
            case '/probe':
              res.statusCode = 302;
              res.headers.set('Location', '/result');
              if (request.method != 'HEAD') res.write('moved');
            case '/fail':
              res.statusCode = 503;
              res.write('later');
            default:
              res.write('final');
          }
          await res.close();
        },
      );
    },
  );

  test(
    'response locations are validated before exposing them to source scripts',
    () {
      final source = _source();
      final base = source.endpoint.resolve('/start');
      Map read(String location, {Uri? uri}) =>
          jsonDecode(
                legadoResponseMetadata(
                  source,
                  Document(
                    uri ?? base,
                    const [],
                    statusCode: 302,
                    location: location,
                    contentLength: 27,
                  ),
                  (target) => target.path != '/blocked',
                ),
              )
              as Map;
      expect(read('/ok?q=1')['headers'], {
        'content-length': '27',
        'location': '${base.origin}/ok?q=1',
      });
      for (final location in [
        'https://other.example/q',
        '//127.0.0.1/q',
        '/blocked',
        '/hidden?access_token=a',
        '/q?%73ession=b',
        '/q#secret',
        'https://someone@catalogue.fixture.example/',
      ]) {
        expect(read(location)['headers'], {
          'content-length': '27',
        }, reason: location);
      }
      expect(read('/ok', uri: base.replace(query: 'password=x'))['url'], '');
    },
  );

  test(
    'cursor state is bounded by query, page, revision and access generation',
    () {
      final memory = LegadoMemory();
      final source = _source();
      final state = memory.forSource(source, (1, 1))..value = 'author';
      final first = state.begin('春秋', 1);
      first.variables['surl'] = '/page1';
      first.commit();
      expect(state.begin('other', 2).variables, isEmpty);
      expect(state.begin('春秋', 3).variables, isEmpty);
      final second = state.begin('春秋', 2);
      expect(second.variables, {'surl': '/page1'});
      final restarted = state.begin('春秋', 1);
      expect(restarted.variables, isEmpty);
      second.commit();
      expect(state.begin('春秋', 3).variables, isEmpty);
      expect(memory.forSource(_source(script: '/v2'), (1, 1)).value, isEmpty);
      expect(memory.forSource(_source(), (1, 1)).value, 'author');
      expect(memory.forSource(source, (2, 1)).value, isEmpty);
    },
  );

  test(
    'catalogue prefix and per-book reversal combine after whole-book deduplication',
    () async {
      await withPublicationCatalogue(
        (_) async {
          final http = MediaHttpClient();
          try {
            final client = BookClient(DocumentClient(http));
            for (final minus in [false, true]) {
              final source = _source(prefix: minus ? '-' : '');
              for (final reverse in [false, true]) {
                final book = Book(
                  source.id,
                  BookKind.text,
                  '春秋',
                  '',
                  source.endpoint,
                  variables: {'book.reverseToc': reverse ? '1' : '0'},
                );
                final chapters = await client.chapters(
                  source,
                  book,
                  CancellationToken(),
                );
                final expected = minus ? ['初版', '二', '三'] : ['二', '新版', '三'];
                expect(
                  chapters.map((c) => c.title),
                  minus != reverse ? expected.reversed : expected,
                );
                expect(chapters.first.nextChapterId, chapters[1].id);
              }
            }
          } finally {
            http.close();
          }
        },
        respond: (request) async {
          request.response.headers.contentType = ContentType.html;
          request.response.write(
            request.uri.path == '/more'
                ? '<li><a href="/one">新版</a></li><li><a href="/three">三</a></li>'
                : '<li><a href="/one">初版</a></li><li><a href="/two">二</a></li><a id="next" href="/more">下页</a>',
          );
          await request.response.close();
        },
      );
    },
  );
}

void _postResponseTests() {
  test(
    'Jsoup POST response access requires a fresh search review and keeps connect distinct',
    () {
      final source = _source(
        script: r'''@js:java.post('/form','q='+key,{}).header('Location')''',
      );
      final connect = _source(
        script:
            r'''@js:java.connect('/form,{"method":"POST","body":"q='+key+'"}').url()''',
      );
      expect(source.needsSearchReview, isTrue);
      expect(source.legado!.readsSearchPost, isTrue);
      expect(bookScriptApprovalKey(source), startsWith('post-response-v1:'));
      expect(
        bookScriptApprovalKey(BookSource.fromJson(source.toJson())),
        bookScriptApprovalKey(source),
      );
      expect(connect.legado!.readsSearchPost, isFalse);
      expect(bookScriptApprovalKey(connect), startsWith('helpers-form-v1:'));
      final base = source.endpoint.resolve('/e/search/index.php');
      Map read(String location) =>
          jsonDecode(
                legadoResponseMetadata(
                  source,
                  Document(base, const [], statusCode: 302, location: location),
                  (uri) => uri.path.startsWith('/e/search/'),
                  originalLocation: true,
                ),
              )
              as Map;
      for (final allowed in [
        'result/?searchid=35',
        '/e/search/result/?page=1',
        '?page=2',
      ]) {
        expect(read(allowed)['headers'], {'location': allowed});
      }
      for (final invalid in [
        '../private',
        'https://off.example/e/search/',
        'result/?%74oken=a',
        'result#fragment',
        'result,{"method":"POST"}',
        'result?key={{key}}',
        'result\\other',
        'result<one,two>',
      ]) {
        expect(() => read(invalid), throwsFormatException, reason: invalid);
      }
    },
  );
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/legado_online_speech.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_speech_engine.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/legado_packages.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/publication_catalogue_fixture.dart';
import '../../test_support/verified_temp_directory.dart';

const _voice = {
  'name': '示例音色',
  'url':
      'https://voice.example/tts?text={{java.encodeURI(java.encodeURI(speakText))}}',
};
const _feed = {
  'sourceName': '目录',
  'sourceUrl': 'https://legado.aoaostar.com',
  'ruleArticles': 'id.content@h3',
  'ruleTitle': 'a@textNodes',
  'ruleLink': 'a@href',
};

void main() {
  test('SSML voice templates are rebuilt with escaped text and no credentials', () {
    const escape =
        r"""{{String(speakText).replace(/&/g, '&amp;').replace(/"/g, '&quot;').replace(/'/g, '&apos;').replace(/</g, '&lt;').replace(/>/g, '&gt;')}}""";
    const markup =
        '<speak xmlns="http://www.w3.org/2001/10/synthesis" xmlns:mstts="http://www.w3.org/2001/mstts" xmlns:emo="http://www.w3.org/2009/10/emotionml" version="1.0" xml:lang="zh-CN"> '
        '<voice name="zh-CN-TestNeural"> <mstts:express-as style="calm" styledegree="0.01" > <prosody rate="{{speakSpeed + 55}}%" pitch="0%" volume="+100%"> $escape </prosody> </mstts:express-as> </voice> </speak>';
    const headers = {
      'Content-Type': 'text/plain',
      'Authorization': 'Bearer ',
      'Format': 'audio-24khz-48kbitrate-mono-mp3',
    };
    String template(String body) =>
        'https://voice.example/api,${jsonEncode({'method': 'POST', 'body': body})}';
    final raw = {
      'name': '音色',
      'header': jsonEncode(headers),
      'url': template(markup),
    };
    final engine = LegadoSpeechEngine.parse(raw);
    expect(engine.toJson().toString(), isNot(contains('Authorization')));
    final request = LegadoSpeechEngine.parse(
      engine.toJson(),
    ).request('<voice>&');
    expect(request.ssml, contains('&lt;voice&gt;&amp;'));
    expect(request.format, headers['Format']);
    expect(
      () => LegadoSpeechEngine.parse({
        ...raw,
        'header': {...headers, 'Authorization': 'Bearer secret'},
      }),
      throwsFormatException,
    );
    expect(
      () => LegadoSpeechEngine.parse({
        ...raw,
        'url': template(markup.replaceFirst('calm', '<audio/>')),
      }),
      throwsFormatException,
    );
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  test('only typed, fixed public release files are recognized', () {
    expect(LegadoPackage.values.map((f) => f.id).toSet(), hasLength(14));
    for (final file in LegadoPackage.values) {
      expect(LegadoPackage.match(file.url()), file);
      expect(LegadoPackage.match(file.url(pages: true)), file);
      final voice = file.kind == LegadoPackageKind.speech;
      expect(
        LegadoPackage.alternateSubscription(file.url()),
        voice ? null : file.url(pages: true),
      );
      expect(
        LegadoPackage.alternateSubscription(file.url(pages: true)),
        voice ? null : file.url(),
      );
      expect(
        LegadoPackage.alternateSubscription(file.url().replace(query: 'v=1')),
        isNull,
      );
      expect(
        LegadoPackage.match(file.url().replace(host: 'mirror.example')),
        isNull,
      );
    }
  });
  test(
    'subscription directory keeps supported data and ignores unrelated links',
    () async {
      final source = parseBookSourceRecord(_feed);
      final page = await runLegadoJob(
        LegadoJob(
          source,
          source.endpoint,
          LegadoOperation.articles,
          input:
              '<ul><li><p>书源</p><ul><li><a href="/sources/71e56d4f.json">访问</a></li><li>更新于今天</li></ul></li>'
              '<li><p>未知</p><ul><li><a href="https://other.example/sources/71e56d4f.json">访问</a></li></ul></li></ul>',
        ),
        CancellationToken(),
      );
      expect(page.chapters.single.body, contains('更新于今天'));
    },
  );
  test('wiki only exposes visible docs in the public collection', () async {
    final source = parseBookSourceRecord({
      ..._feed,
      'sourceUrl': 'https://www.yuque.com/legado/wiki',
    });
    final data = Uri.encodeComponent(
      jsonEncode({
        'book': {
          'namespace': 'legado/wiki',
          'public': 1,
          'toc': [
            {'type': 'DOC', 'title': '介绍', 'url': 'intro', 'visible': 1},
            {'type': 'DOC', 'title': '隐藏', 'url': 'hidden', 'visible': 0},
            {'type': 'DOC', 'title': '越界', 'url': '../other', 'visible': 1},
          ],
        },
      }),
    );
    final page = await runLegadoJob(
      LegadoJob(
        source,
        source.endpoint,
        LegadoOperation.articles,
        input:
            '<script>window.appData = JSON.parse(decodeURIComponent("$data"))</script>',
      ),
      CancellationToken(),
    );
    expect(page.chapters.single.uri.path, '/legado/wiki/intro');
  });
  test(
    'DUI requests override the placeholder voice and preserve text encoding',
    () {
      final engine = LegadoSpeechEngine.parse({
        'name': '示例',
        'url':
            'https://dds.dui.ai/runtime/v1/synthesize?voiceId=default&text={{java.encodeURI(java.encodeURI(speakText))}}&voiceId=selected',
      });
      final uri = engine.request('春&秋').uri;
      expect(uri.queryParametersAll['voiceId'], ['selected']);
      expect(uri.queryParameters['text'], Uri.encodeComponent('春&秋'));
    },
  );
  test(
    'voice expressions encode text once per declared level, skip login and unsupported records',
    () async {
      final parsed = await parseLegadoVoices(
        jsonEncode([
          _voice,
          _voice,
          {..._voice, 'header': '{"Authorization":"Bearer "}'},
          {..._voice, 'loginUrl': '/login'},
          {
            ..._voice,
            'url': 'https://voice.example/tts?text={{someJS(speakText)}}',
          },
          {..._voice, 'url': 'https://127.0.0.1/?text={{speakText}}'},
          {
            ..._voice,
            'url': 'https://voice.example/?token=example&text={{speakText}}',
          },
        ]),
      );
      expect(parsed.skipped, 6);
      expect(
        parsed.voices.single.request('一&二').uri.queryParameters['text'],
        Uri.encodeComponent('一&二'),
      );
      final post = LegadoSpeechEngine.parse({
        'name': '表单',
        'url':
            'http://voice.example/api,{"method":"POST","body":"text={{speakText}}&speed={{(speakSpeed + 5) / 10 + 4}}"}',
      });
      expect(post.request('一&二').form, {'text': '一&二', 'speed': '5.0'});
      expect(post.endpoint.scheme, 'https');
      await expectLater(
        decodeOnlineSpeech(Uint8List(20), CancellationToken()),
        throwsFormatException,
      );
    },
  );
  _subscriptionTests();
}

void _subscriptionTests() {
  test(
    'GitHub subscription, refresh, search, offline download and revocable voice session',
    () async {
      final root = await VerifiedTempDirectory.create('legado-http-');
      var version = 1;
      var empty = false;
      try {
        await HttpOverrides.runWithHttpOverrides(
          () => withPublicationCatalogue(
            (server) async {
              final services = AppServices.scoped(
                root.directory,
                AppDatabase.memory(),
              );
              try {
                await services.settings.load();
                await services.supervision.load();
                final repo = services.books;
                final token = CancellationToken();
                final link = LegadoPackage.curated.url().toString();
                final alternate = LegadoPackage.curated.url(pages: true);
                Future<void> cannotRefresh(Uri uri) async {
                  final before = server.requests.length;
                  await expectLater(
                    repo.subscribe(
                      uri.toString(),
                      token,
                      refreshAlternate: true,
                    ),
                    throwsFormatException,
                  );
                  expect(server.requests, hasLength(before));
                }

                await cannotRefresh(alternate);
                final batch = await repo.subscribe(link, token);
                expect(batch.parsed.sources, hasLength(1));
                expect(batch.changes.added, 1);
                final source = batch.parsed.sources.single;
                expect(
                  (await repo.sources(BookKind.text))
                      .singleWhere((entry) => entry.source.id == source.id)
                      .enabled,
                  isFalse,
                );
                await repo.saveSource(source, {
                  'enabled': true,
                  'favorite': true,
                });
                version = 2;
                await cannotRefresh(LegadoPackage.ice.url(pages: true));
                await cannotRefresh(LegadoPackage.sanwuTts.url(pages: true));
                await cannotRefresh(alternate.replace(host: 'other.example'));
                await cannotRefresh(alternate.replace(query: 'v=1'));
                final swapped = await repo.subscribe(
                  alternate.toString(),
                  token,
                  refreshAlternate: true,
                );
                expect(swapped.changes.updated, 1);
                expect(server.requests.last, alternate);
                final savedLink = (await repo.subscriptions()).single;
                expect(savedLink.url.toString(), link);
                expect(savedLink.count, 1);
                final refreshed = (await repo.sources(
                  BookKind.text,
                )).singleWhere((e) => e.source.id == source.id);
                expect(refreshed.subscriptionId, savedLink.id);
                expect(refreshed.favorite, isTrue);
                expect(refreshed.source.name, '样本2');
                final result = await repo.find(
                  BookKind.text,
                  '春',
                  token,
                  sourceId: source.id,
                  searchPages: {source.id: 2},
                );
                final book = result.books.single;
                expect(book.title, '春2');
                final chapter = (await repo.chapters(book, token)).first;
                await repo.download(book, chapter, token);
                expect(
                  (await repo.offlineText(book, chapter, token)).body,
                  '甲\n\n乙',
                );
                expect(
                  server.requests.where((uri) => uri.path == '/second'),
                  isEmpty,
                );

                final catalog = OnlineBookVoices(repo);
                final pack = LegadoPackage.sanwuTts;
                final loaded = await catalog.load(pack.url(), token);
                final voice = loaded.voices.single;
                expect((await catalog.installed())[pack]!.single.id, voice.id);
                empty = true;
                await expectLater(
                  catalog.load(pack.url(), token),
                  throwsFormatException,
                );
                expect((await catalog.installed())[pack], hasLength(1));
                final sharing = services.externalSharingPolicy;
                await sharing.load();
                OnlineSpeechSession session() => OnlineSpeechSession(
                  repo,
                  book,
                  chapter,
                  voice,
                  sharing,
                  () => true,
                );
                await expectLater(
                  session().synthesize('示例', token),
                  throwsA(isA<ContentBlocked>()),
                );
                expect(
                  server.requests.where((uri) => uri.host == 'voice.example'),
                  isEmpty,
                );
                final target = OnlineSpeechSession.target(voice);
                await sharing.setConsent(target, true);
                final active = session();
                expect(
                  (await active.synthesize(
                    '示例',
                    token,
                  )).duration.inMilliseconds,
                  100,
                );
                await sharing.setConsent(target, false);
                expect(active.allowed(), isFalse);
                await catalog.remove(pack);
                expect(await catalog.installed(), isEmpty);
                final old = (await repo.sources(
                  BookKind.text,
                )).singleWhere((e) => e.source.id == source.id);
                expect(old.enabled, isTrue);
                version = 3;
                expect((await repo.subscribe(link, token)).changes.updated, 1);
                final changed = (await repo.sources(
                  BookKind.text,
                )).singleWhere((e) => e.source.id == source.id);
                expect(changed.enabled, isFalse);
                expect(changed.favorite, isTrue);
                expect(changed.source.legado!.cautions, isNotEmpty);
                await expectLater(
                  repo.setSourcesEnabled(
                    BookKind.text,
                    {source.id},
                    true,
                    reviewed: [old],
                  ),
                  throwsA(isA<ContentBlocked>()),
                );
                await repo.setSourcesEnabled(
                  BookKind.text,
                  {source.id},
                  true,
                  reviewed: [changed],
                );
                expect(
                  (await repo.sources(
                    BookKind.text,
                  )).singleWhere((e) => e.source.id == source.id).enabled,
                  isTrue,
                );
              } finally {
                await services.close();
              }
            },
            extraHosts: {
              'raw.githubusercontent.com',
              'legado.aoaostar.com',
              'voice.example',
            },
            respond: (request) async {
              final response = request.response;
              final path = request.uri.path;
              if (path == '/tts') {
                response.headers.contentType = ContentType('audio', 'wav');
                response.add(_wave());
              } else if (path.endsWith('.json')) {
                response.headers.contentType = ContentType.json;
                if (request.headers.value(HttpHeaders.acceptEncodingHeader) !=
                    'gzip') {
                  response.statusCode = HttpStatus.notAcceptable;
                  await response.close();
                  return;
                }
                final payload = jsonEncode(
                  path.endsWith('19db2f5e.json')
                      ? (empty ? [] : [_voice])
                      : [
                          _feed,
                          {
                            'bookSourceName': '样本$version',
                            'bookSourceUrl':
                                'https://catalogue.fixture.example',
                            if (version == 3)
                              'loginUrl':
                                  'https://catalogue.fixture.example/login',
                            'searchUrl': '/search?page={{page}}&q={{key}}',
                            'ruleSearch': {
                              'bookList': 'li',
                              'name': 'a@text',
                              'bookUrl': 'a@href',
                            },
                            'ruleToc': {
                              'chapterList': 'a',
                              'chapterName': 'text',
                              'chapterUrl': 'href',
                            },
                            'ruleContent': {
                              'content': 'p@text',
                              'nextContentUrl': 'a@href',
                            },
                          },
                        ],
                );
                if (path.endsWith('19db2f5e.json') || version == 2) {
                  // The fixture's Dart HttpClient auto-decodes plain gzip.
                  // Its alias preserves the bytes for the app's own decoder.
                  response.headers.set(
                    HttpHeaders.contentEncodingHeader,
                    'x-gzip',
                  );
                  response.add(gzip.encode(utf8.encode(payload)));
                } else {
                  response.write(payload);
                }
              } else {
                response.headers.contentType = ContentType.html;
                response.write(switch (path) {
                  '/search' =>
                    '<li><a href="/toc">春${request.uri.queryParameters['page']}</a></li>',
                  '/toc' => '<a href="/first">一</a><a href="/second">二</a>',
                  '/first' => '<p>甲</p><a href="/more">下一页</a>',
                  '/more' => '<p>乙</p><a href="/second">下一页</a>',
                  _ => '<p>不应请求</p>',
                });
              }
              await response.close();
            },
          ),
          _TestNetwork(),
        );
      } finally {
        await root.delete();
      }
    },
  );
}

class _TestNetwork extends HttpOverrides {}

Uint8List _wave() {
  final buffer = Uint8List(1644);
  ByteData.sublistView(buffer)
    ..setUint32(0, 0x52494646)
    ..setUint32(4, 1636, Endian.little)
    ..setUint32(8, 0x57415645)
    ..setUint32(12, 0x666d7420)
    ..setUint32(16, 16, Endian.little)
    ..setUint16(20, 1, Endian.little)
    ..setUint16(22, 1, Endian.little)
    ..setUint32(24, 8000, Endian.little)
    ..setUint32(28, 16000, Endian.little)
    ..setUint16(32, 2, Endian.little)
    ..setUint16(34, 16, Endian.little)
    ..setUint32(36, 0x64617461)
    ..setUint32(40, 1600, Endian.little);
  return buffer;
}

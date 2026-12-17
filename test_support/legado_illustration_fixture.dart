import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/book_mixed_content.dart';
import 'package:zero_player/features/books/domain/book.dart';

import 'publication_catalogue_fixture.dart';
import 'verified_temp_directory.dart';

final illustrationBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAEUlEQVR4nGP4z8DwH4QZYAwAR8oH+WdZbrcAAAAASUVORK5CYII=',
);

class _LocalNetwork extends HttpOverrides {}

Future<void> checkLegadoIllustrations() async {
  final temp = await VerifiedTempDirectory.create('legado-illustrated-');
  var broken = false;
  final mediaAgents = <String?>[];
  var revision = 1;
  final source = parseBookSourceRecord({
    'bookSourceName': '插图测试',
    'header': {'User-Agent': 'TestBookReader/1.2'},
    'bookSourceUrl': 'https://catalogue.fixture.example',
    'searchUrl': '/search?q={{key}}',
    'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
    'ruleToc': {
      'chapterList': 'li',
      'chapterName': 'a@text',
      'chapterUrl': 'a@href',
    },
    'ruleContent': {
      'content': 'id.content@html',
      'nextContentUrl': 'a@href',
      'imageStyle': 'FULl',
      'replaceRegex': r'##广告开头[\s\S]*?广告结尾',
    },
  });
  try {
    await HttpOverrides.runWithHttpOverrides(
      () => withPublicationCatalogue(
        (fixture) async {
          final services = AppServices.scoped(
            temp.directory,
            AppDatabase.memory(),
          );
          try {
            await services.settings.load();
            await services.supervision.load();
            final repo = services.books;
            final token = CancellationToken();
            await repo.importSources([source]);
            final entry = (await repo.sourceEntry(BookKind.text, source.id))!;
            await repo.setSourcesEnabled(
              BookKind.text,
              {source.id},
              true,
              reviewed: [entry],
            );
            final book = (await repo.find(
              BookKind.text,
              '插图',
              token,
              sourceId: source.id,
            )).books.single;
            final chapters = await repo.chapters(book, token);
            final chapter = chapters.first;
            final first = source.endpoint.resolve('/one/a.png');
            final second = source.endpoint.resolve('/two/b.png');
            const text = '正文1\n\n中段\n\n结尾';
            expect(await repo.readText(book, chapter, token), text);
            final online = await repo.mixedReading(
              book,
              chapter,
              token,
              expectedText: text,
            );
            expect(online.whereType<BookImageSegment>().map((p) => p.address), [
              first,
              first,
              second,
            ]);
            expect(
              online.whereType<BookImageSegment>().map((p) => p.style),
              everyElement('FULL'),
            );
            expect(online.whereType<BookTextSegment>().map((p) => p.text), [
              '正文1',
              '中段',
              '结尾',
            ]);
            expect(
              await repo.mixedReading(
                book,
                chapter,
                token,
                expectedText: '另一版',
              ),
              isEmpty,
            );
            expect(
              await repo.mixedReading(book, chapter, token, offlineOnly: true),
              isEmpty,
            );
            await repo.download(book, chapter, token);
            expect(fixture.requests.where((u) => u.path.endsWith('.png')), [
              first,
              second,
            ]);
            expect(mediaAgents, ['TestBookReader/1.2', 'TestBookReader/1.2']);
            final store = repo.store;
            await store.clearReadingCache(book);
            final count = fixture.requests.length;
            Future<void> checkSaved() async {
              expect(
                await repo.readText(book, chapter, token, offlineOnly: true),
                text,
              );
              final saved = await repo.mixedReading(
                book,
                chapter,
                token,
                offlineOnly: true,
              );
              expect(
                saved.whereType<BookImageSegment>().map((p) => p.address),
                [first, first, second],
              );
              for (final image in saved.whereType<BookImageSegment>()) {
                expect(image.digest, hasLength(64));
                expect(
                  await repo.chapterImageBytes(
                    book,
                    image.address,
                    token,
                    chapter: chapter,
                    offlineOnly: true,
                  ),
                  illustrationBytes,
                );
              }
            }

            await checkSaved();
            expect(await repo.reusableDownloads(book, [chapter], token), {
              chapter.id,
            });
            expect(fixture.requests, hasLength(count));
            final previous = (await store.provenText(book, chapter))!;
            await expectLater(
              store.saveProvenText(
                book,
                chapter,
                '中断的下载',
                previous.evidence,
                () async {},
                segments: [
                  const BookTextSegment('中断的下载'),
                  BookImageSegment(second, style: 'FULL'),
                ],
                illustrations: {second: illustrationBytes},
                checkBeforeCommit: () => throw const RequestCancelled(),
              ),
              throwsA(isA<RequestCancelled>()),
            );
            await checkSaved();
            broken = true;
            revision = 2;
            await expectLater(
              repo.download(book, chapter, token),
              throwsA(isA<Exception>()),
            );
            await checkSaved();
            final key = 'books_image_data:${book.id}:${chapter.id}:0';
            await store.writeBookValue(book, key, base64Encode([7, 8, 9]));
            expect(
              await repo.reusableDownloads(book, [chapter], token),
              isEmpty,
            );
            await expectLater(
              repo.chapterImageBytes(
                book,
                first,
                token,
                chapter: chapter,
                offlineOnly: true,
              ),
              throwsFormatException,
            );
            broken = false;
            revision = 1;
            await repo.download(book, chapter, token);
            await checkSaved();
            await store.saveProvenText(
              book,
              chapter,
              '纯文字',
              previous.evidence,
              () async {},
            );
            expect(await store.offlineImages(book, chapter), isNull);
            await store.saveBook(book, chapters: chapters);
            await store.vault.create('fixture-123');
            await store.moveToVault(book);
            await repo.download(book, chapter, token);
            expect(
              await store.db.rows(
                "SELECT key FROM app_meta WHERE key GLOB 'books_image_data:*'",
              ),
              isEmpty,
            );
            await checkSaved();
            store.vault.lock();
            expect(await store.offlineImages(book, chapter), isNull);
            await store.vault.unlock('fixture-123');
            await store.deleteText(book, chapter);
            expect(await store.offlineImages(book, chapter), isNull);
            expect(await store.provenText(book, chapter), isNull);
          } finally {
            await services.close();
          }
        },
        respond: (req) async {
          final res = req.response;
          final path = req.uri.path;
          if (path.endsWith('.png')) {
            mediaAgents.add(req.headers.value('user-agent'));
            res.headers.contentType = ContentType('image', 'png');
            res.add(
              broken && path == '/two/b.png' ? [1, 2, 3] : illustrationBytes,
            );
          } else {
            res.headers.contentType = ContentType.html;
            res.write(switch (path) {
              '/search' => '<li><a href="/book">插图</a></li>',
              '/book' => '<li><a href="/one/start">章节</a></li>',
              '/one/start' =>
                '<div id="content">正文$revision<img data-src="a.png" src="bad.png"><img src="a.png"><img src="https://other.example/off.png"><p>中段</p>广告开头<img src="ad.png"></div><a href="/two/end">下一页</a>',
              '/two/end' =>
                '<div id="content">广告结尾<img data-srcset="https://other.example/off.png 1x, b.png 2x, ignored.png 3x" src="placeholder.png">结尾</div>',
              _ => '',
            });
          }
          await res.close();
        },
      ),
      _LocalNetwork(),
    );
  } finally {
    await temp.delete();
  }
}

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/books_repository.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_work_archive.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';

import 'book_assistant_fixture.dart';
import 'model_service_fixture.dart';

const summaryFirstVolume = '上卷航路';
const summaryLaterVolume = '下卷来信';
const summaryRepeatedPhrase = '星灯🙂';
const summaryEarlyPoint = '水手初次记下$summaryRepeatedPhrase。';
const summaryLatePoint = '船长在岸边再次记下$summaryRepeatedPhrase。';
const summaryFuturePoint = '未读来信记下了船队的去向。';
const summaryRawOnly = '未选入摘要的原始尾句';
const summaryFirstBody = '领航员点亮星灯。水手登记时刻。$summaryRawOnly。';
const summaryModelFinding = '前后两处记录表明星灯用于确认航线。';
const summaryModelName = 'summary-fixture-model';
const summaryBranchName = '冰岸改写线';
const summaryBranchPoint = '船长在冰岸再次记下$summaryRepeatedPhrase。';
const summaryNewerPoint = '船长在港口再次记下$summaryRepeatedPhrase。';
const summaryLongVolume = '远航全卷';
const summaryRollupEarly = '起程先用星灯确认出发的航向。';
const summaryRollupLate = '抵达时再次用星灯核对航线。';
const summaryRollupFinding = '船队在启程和抵达时都用星灯校验航线。';
const summaryThroughputChapters = 10000;
const summaryThroughputGap = 5000;
const summaryThroughputLastVolume = '万章末卷';

Future<void> saveSummaryThroughputFixture(
  BooksRepository books,
  Book book,
  BookChapter first,
) async {
  await _setSummaryReaderPreferences(books);
  final store = books.store;
  final template = (await store.provenText(book, first))!.evidence;
  final chapters = [
    BookChapter(first.title, first.uri, request: first.request, volume: '万章上卷'),
    for (var number = 2; number <= summaryThroughputChapters; number++)
      BookChapter(
        '航路第 $number 章',
        book.uri.resolve('/summary-throughput/$number'),
        volume: number == summaryThroughputChapters
            ? summaryThroughputLastVolume
            : '万章上卷',
      ),
  ];
  await store.saveBook(book, chapters: chapters, favorite: true);
  await store.saveText(book, chapters[summaryThroughputGap - 1], '仅有旧缓存的缺章。');
  final firstParagraph = '守卫点起巡夜的灯。船队沿着河岸前进。' * 36;
  final secondParagraph = '掌舵人记录了风向。远处的桥已经亮灯。' * 36;
  const batchChapters = 128;
  for (var start = 1; start < chapters.length; start += batchChapters) {
    await store.db.batch((batch) {
      for (
        var index = start;
        index < start + batchChapters && index < chapters.length;
        index++
      ) {
        final number = index + 1;
        if (number == summaryThroughputGap) continue;
        final chapter = chapters[index];
        final proof = BookDownloadEvidence(
          target: book,
          targetChapter: chapter,
          targetFingerprint: template.targetFingerprint,
          targetEpoch: template.targetEpoch,
          origin: book,
          originChapter: chapter,
          originFingerprint: template.originFingerprint,
          originEpoch: template.originEpoch,
        );
        final body = number == summaryThroughputChapters
            ? '$summaryEarlyPoint\n\n$summaryLatePoint'
            : '这是第 $number 章。$firstParagraph\n\n$secondParagraph';
        final record = jsonEncode({'body': body, 'evidence': proof.toJson()});
        final hash = sha256.convert(utf8.encode(record)).toString();
        final key = '${book.id}:${chapter.id}';
        batch.customStatement('INSERT INTO app_meta VALUES(?,?)', [
          'books_proven_text_record:$key:$hash',
          record,
        ]);
        batch.customStatement('INSERT INTO app_meta VALUES(?,?)', [
          'books_proven_text_current:$key',
          jsonEncode({'hash': hash}),
        ]);
      }
    });
  }
}

Future<List<BookChapter>> saveBookSummaryFixture(
  BooksRepository books,
  Book book,
  BookChapter first,
) async {
  await _setSummaryReaderPreferences(books);
  final catalog = [
    BookChapter(
      first.title,
      first.uri,
      request: first.request,
      volume: summaryFirstVolume,
    ),
    BookChapter(
      '缺下载章',
      book.uri.replace(path: '/summary/2'),
      volume: summaryFirstVolume,
    ),
    BookChapter(
      '航线终点',
      book.uri.replace(path: '/summary/3'),
      volume: summaryFirstVolume,
    ),
    BookChapter(
      '来信',
      book.uri.replace(path: '/summary/4'),
      volume: summaryLaterVolume,
    ),
  ];
  await books.store.saveBook(book, chapters: catalog, favorite: true);
  await saveBookSummaryChapter(
    books,
    book,
    catalog[2],
    '$summaryEarlyPoint\n\n$summaryLatePoint',
  );
  await saveBookSummaryChapter(books, book, catalog[3], summaryFuturePoint);
  return catalog;
}

Future<void> saveLongBookSummaryFixture(
  BooksRepository books,
  Book book,
  BookChapter first,
) async {
  await _setSummaryReaderPreferences(books);
  final chapters = [
    BookChapter(
      first.title,
      first.uri,
      request: first.request,
      volume: summaryLongVolume,
    ),
    for (var number = 2; number <= 16; number++)
      BookChapter(
        '航程第 $number 章',
        book.uri.replace(path: '/long-summary/$number'),
        volume: number <= 15 ? summaryLongVolume : summaryLaterVolume,
      ),
  ];
  await books.store.saveBook(book, chapters: chapters, favorite: true);
  for (var number = 3; number <= chapters.length; number++) {
    final body = switch (number) {
      14 => '$summaryEarlyPoint\n\n$summaryLatePoint',
      16 => summaryFuturePoint,
      _ => '第 $number 次航程记录：水手清点桅杆。',
    };
    await saveBookSummaryChapter(books, book, chapters[number - 1], body);
  }
}

Future<void> _setSummaryReaderPreferences(BooksRepository books) =>
    books.store.write(
      'books_reader_preferences',
      const ReaderPreferences(
        mode: ReaderTurnMode.scroll,
        justify: false,
        preloadChapters: 0,
      ).toJson(),
    );

Future<void> saveBookSummaryBranch(
  BooksRepository books,
  Book book,
  List<BookChapter> catalog,
) async {
  final token = CancellationToken();
  final third = catalog[2];
  final snapshot = await BookReadingSnapshotReader(
    books,
  ).readLocal(book, third, token);
  final offset = snapshot.body.indexOf(summaryLatePoint);
  final variants = BookChapterVariants(books, book, third);
  final branch = await variants.adoptOriginalWorkDraft(
    anchor: snapshot.anchor(offset, offset + summaryLatePoint.length),
    draft: summaryBranchPoint,
    name: summaryBranchName,
    token: token,
  );
  final edition = branch.head!;
  final body = '$summaryEarlyPoint\n\n$summaryBranchPoint';
  final display = workDraftChapter(
    book.id,
    third.id,
    liveWorkReadingScope(branch.id, edition),
    body,
  );
  await variants.adoptWorkDraft(
    branchId: branch.id,
    edition: edition,
    anchor: display.anchor(
      third.id,
      body.indexOf(summaryBranchPoint),
      body.length,
    ),
    draft: summaryNewerPoint,
    token: token,
  );
}

Future<ModelService> configureSummaryFixtureModel(AppServices services) async {
  final service = await saveFixtureModel(
    services.modelServices,
    label: '分卷综合夹具',
    endpoint: Uri.https('summary-model.fixture.example', '/v1'),
    model: summaryModelName,
  );
  final bindings = ModelSceneBindings(services.modelServices);
  await bindings.assign(
    scene: ModelScene.summary,
    previous: await bindings.load(() {}),
    mode: ModelBindingMode.service,
    service: service,
    check: () {},
  );
  return service;
}

Map<String, Object?> summaryFixturePayload(String jsonBody) {
  final request = jsonDecode(jsonBody) as Map;
  final messages = request['messages'] as List;
  final user = (messages.last as Map)['content'] as String;
  return (jsonDecode(
            user
                .split('\n')
                .singleWhere((line) => line.startsWith('{"coverage"')),
          )
          as Map)
      .cast<String, Object?>();
}

String configuredSummaryFixtureReply({
  List<String> sources = const ['1.1', '3.2'],
}) => chatCompletionFixture(
  jsonEncode({
    'points': [
      {'text': summaryModelFinding, 'sources': sources},
    ],
    'limitations': '第 2 章缺少已核对的资料。',
  }),
);

Future<void> saveBookSummaryChapter(
  BooksRepository books,
  Book book,
  BookChapter chapter,
  String body,
) async {
  final proof = await books.downloadGuard.capture(book, chapter, book, chapter);
  final lease = books.downloadGuard.lease();
  await books.store.saveProvenText(
    book,
    chapter,
    body,
    proof,
    () => books.downloadGuard.validate(proof, expected: lease),
  );
}

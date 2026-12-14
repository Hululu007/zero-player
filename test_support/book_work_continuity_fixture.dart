import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/books/domain/book_work_archive.dart';

import 'book_fixture_source.dart';

final class BookWorkContinuityFixture {
  BookWorkContinuityFixture._(
    this.services,
    this.book,
    this.chapters,
    this.points,
  );

  static const branchName = '甲获救之后';
  static const firstBody = '原来的医师宣布甲已经死去。';
  static const rescuedBody = '甲获救，乙仍以为甲已经死去。';
  static const funeralQuote = '乙来参加葬礼😊';
  static const narratorQuote = '全知叙述确认甲死亡';
  static const funeralBody =
      '消息说$funeralQuote。\n\n$funeralQuote。$narratorQuote。';
  static const inheritBody = '按照遗嘱，祖传印信转交郡守。';
  static const lateBody = '远章原作正文照常可以阅读。';
  static const transfer = '印信转交郡守';
  static const noHeir = '没有继承人';
  static const alive = '叙述者所知甲存活';
  static const dead = '叙述者所知甲已死';
  static const believed = '乙以为甲已死';

  final AppServices services;
  final Book book;
  final List<BookChapter> chapters;
  final ({int first, int funeral, int inheritance, int late}) points;
  final token = CancellationToken();
  late final BookWorkBranch previous;
  late final BookWorkBranch rescued;

  BookChapter at(int number) => chapters[number - 1];
  BookChapterVariants variants(int number) =>
      BookChapterVariants(services.books, book, at(number));

  static Future<BookWorkContinuityFixture> seed(
    AppServices services, {
    bool longCatalog = false,
    int longCatalogLength = 3000,
    String? penultimateBody,
    Map<int, String> chapterTitles = const {},
  }) async {
    final points = longCatalog
        ? (first: 1, funeral: 12, inheritance: 280, late: longCatalogLength)
        : (first: 1, funeral: 2, inheritance: 3, late: 4);
    final source = bookFixtureSource('continuity-fixture.example');
    final books = services.books;
    await services.settings.load();
    await services.supervision.load();
    await books.importSources([source]);
    await books.saveSource(source, {'enabled': true});
    final book = Book(
      source.id,
      BookKind.text,
      '长程衔接样书',
      '',
      source.endpoint.resolve('/work'),
    );
    final chapters = [
      for (var number = 1; number <= points.late; number++)
        BookChapter(
          chapterTitles[number] ?? '第 $number 章',
          source.endpoint.resolve('/chapters/$number'),
        ),
    ];
    await books.store.saveBook(book, chapters: chapters, favorite: true);
    final fixture = BookWorkContinuityFixture._(
      services,
      book,
      chapters,
      points,
    );
    await fixture.saveProof(points.first, firstBody);
    if (longCatalog) await fixture.saveProof(2, '相邻离线原章。');
    await fixture.saveProof(points.funeral, funeralBody);
    await fixture.saveProof(points.inheritance, inheritBody);
    if (penultimateBody != null) {
      await fixture.saveProof(points.late - 1, penultimateBody);
    }
    await fixture.saveProof(points.late, lateBody);
    await fixture._seedStory();
    return fixture;
  }

  Future<void> saveProof(int number, String body) async {
    final books = services.books;
    final chapter = at(number);
    final proof = await books.downloadGuard.capture(
      book,
      chapter,
      book,
      chapter,
    );
    final lease = books.downloadGuard.lease();
    await books.store.saveProvenText(
      book,
      chapter,
      body,
      proof,
      () => books.downloadGuard.validate(proof, expected: lease),
    );
  }

  Future<BookWorkReading> reading(BookWorkBranch branch, {int? number}) async {
    final scope = variants(number ?? points.first);
    final edition = await scope.workEdition(branch.id, branch.head!, token);
    return BookWorkReading.fromWork(
      variants: scope,
      branch: branch,
      revision: (
        id: branch.head!,
        number: branch.count,
        chapterId: scope.chapter.id,
        restoredFrom: null,
      ),
      edition: edition,
    );
  }

  Future<void> _seedStory() async {
    final first = variants(points.first);
    final snapshot = await BookReadingSnapshotReader(
      services.books,
    ).readLocal(book, first.chapter, token);
    final initial = await first.adoptOriginalWorkDraft(
      anchor: snapshot.anchor(0, firstBody.length),
      draft: '原稿中甲死亡，乙也信以为真。',
      name: branchName,
      token: token,
      facts: BookWorkDraftFactChanges(added: [_fate(dead, points.first)]),
    );
    final originalDeath = await _note(initial, points.first, dead);
    final withBelief = await _save(
      initial,
      points.funeral,
      _fate(believed, points.funeral, perspective: '乙'),
      quote: funeralQuote,
    );
    final withNarration = await _save(
      withBelief,
      points.funeral,
      _fate(dead, points.funeral),
      quote: narratorQuote,
    );
    final funeralDeath = await _note(withNarration, points.funeral, dead);
    final withHeir = await _save(
      withNarration,
      points.funeral,
      BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '继承资格',
        property: '状态',
        content: noHeir,
        checked: true,
        dependencies: {funeralDeath.id: funeralDeath.digest},
      ),
    );
    final heir = await _note(withHeir, points.funeral, noHeir);
    previous = await _save(
      withHeir,
      points.inheritance,
      BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '印信',
        property: '归属',
        content: transfer,
        checked: true,
        dependencies: {heir.id: heir.digest},
      ),
    );
    final previousText = (await (await reading(
      previous,
    )).read(at(points.first), token)).body;
    rescued = await first.adoptWorkDraft(
      branchId: previous.id,
      edition: previous.head!,
      anchor: _anchor(previous, points.first, previousText, previousText),
      draft: rescuedBody,
      token: token,
      facts: BookWorkDraftFactChanges(
        added: [
          _fate(alive, points.first),
          _fate(believed, points.first, perspective: '乙'),
        ],
        retired: {originalDeath.id: originalDeath.digest},
      ),
    );
  }

  Future<BookWorkBranch> _save(
    BookWorkBranch branch,
    int number,
    BookStoryEntry entry, {
    String? quote,
  }) async {
    final scope = variants(number);
    final body = quote == null
        ? null
        : (await (await reading(branch)).read(at(number), token)).body;
    return scope.saveWorkStoryEntry(
      expected: branch,
      chapterId: scope.chapter.id,
      entry: entry,
      entryDigest: null,
      token: token,
      evidence: body == null ? null : _anchor(branch, number, body, quote!),
    );
  }

  Future<BookStoryEntry> _note(
    BookWorkBranch branch,
    int number,
    String value,
  ) async {
    final scope = at(number);
    final notes = await variants(number).workStory(
      branch.id,
      branch.head!,
      token,
      firstChapterId: scope.id,
      lastChapterId: scope.id,
    );
    return notes.notes.singleWhere((note) => note.entry.content == value).entry;
  }

  VersionAnchor _anchor(
    BookWorkBranch branch,
    int number,
    String body,
    String quote,
  ) {
    final chapter = at(number);
    final source = workDraftChapter(
      book.id,
      chapter.id,
      liveWorkReadingScope(branch.id, branch.head!),
      body,
    );
    final start = body.lastIndexOf(quote);
    return source.anchor(chapter.id, start, start + quote.length);
  }
}

BookStoryEntry _fate(String content, int from, {String perspective = ''}) =>
    BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '甲',
      property: '生死',
      perspective: perspective,
      content: content,
      checked: true,
      activeChapters: (first: from, last: null),
    );

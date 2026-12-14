import 'dart:convert';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../domain/book.dart';
import '../domain/book_story_entry.dart';
import '../domain/book_text_version.dart';
import '../domain/book_work_outline.dart';
import 'book_chapter_variants.dart';
import 'book_model_authorization.dart';
import 'book_reading_assistant.dart';
import 'book_work_reading.dart';
import 'book_work_stage.dart';
import 'book_work_trial_context.dart';

final class BookWorkOutlineScope {
  BookWorkOutlineScope({
    required this.first,
    required this.last,
    required this.factsFrom,
    required String direction,
    required List<int> adoptedChapters,
  }) : direction = direction.trim(),
       adoptedChapters = List.unmodifiable(adoptedChapters);

  static const maxChapters = BookWorkStageScope.maxChapters;
  final int first, last, factsFrom;
  final String direction;
  final List<int> adoptedChapters;

  void validate(int catalogLength) {
    if (first < 1 ||
        last < first ||
        last > catalogLength ||
        last - first + 1 > maxChapters ||
        factsFrom < 1 ||
        factsFrom > first) {
      throw const FormatException('请选择 1–12 个章节，并核对设定起点');
    }
    if (direction.isEmpty ||
        direction.length > BookReadingAssistant.maxInputLength) {
      throw const FormatException('请输入本次提纲的写作目标');
    }
  }
}

typedef _OutlineExcerpt = ({
  int number,
  BookChapter chapter,
  bool adopted,
  VersionAnchor opening,
  VersionAnchor? ending,
});

/// A one-request outline only sees explicitly selected chapters in a pinned branch.
final class BookWorkOutlinePlan {
  BookWorkOutlinePlan._(
    this.reading,
    this.branch,
    this.scope,
    this._excerpts,
    this.facts,
    this._checkReader,
    this._token,
  );

  final BookWorkReading reading;
  final BookWorkBranch branch;
  final BookWorkOutlineScope scope;
  final List<_OutlineExcerpt> _excerpts;
  final BookWorkTrialContext facts;
  final void Function(String) _checkReader;
  final CancellationToken _token;
  BookChapter get firstChapter => _excerpts.first.chapter;
  VersionAnchor get anchor => _excerpts.first.opening;

  int get excerptLength => _excerpts.fold(
    0,
    (count, part) =>
        count + part.opening.quote.length + (part.ending?.quote.length ?? 0),
  );

  late final ConfiguredWorkOutlineRecipe recipe = (
    first: scope.first,
    last: scope.last,
    material: jsonEncode({
      'outlineRange': [scope.first, scope.last],
      'chapters': [
        for (final part in _excerpts)
          {
            'chapter': part.number,
            'title': part.chapter.title,
            'adopted': part.adopted,
            'opening': part.opening.quote,
            'ending': ?part.ending?.quote,
          },
      ],
    }),
  );

  static Future<BookWorkOutlinePlan> prepare({
    required BookWorkReading reading,
    required BookWorkBranch branch,
    required BookWorkOutlineScope scope,
    required void Function(String) check,
    required CancellationToken token,
  }) async {
    scope.validate(reading.chapters.length);
    final first = reading.chapters[scope.first - 1];
    final variants = BookChapterVariants(reading.books, reading.book, first);
    await _verifyHead(reading, branch, variants, token);
    check(scope.direction);
    final facts = await _readFacts(reading, scope, token);
    check(facts.json);
    final excerpts = <_OutlineExcerpt>[
      for (var number = scope.first; number <= scope.last; number++)
        await _readExcerpt(reading, number, check, token),
    ];
    final result = BookWorkOutlinePlan._(
      reading,
      branch,
      scope,
      List.unmodifiable(excerpts),
      facts,
      check,
      token,
    );
    result.check(result.recipe.material);
    await _verifyHead(reading, branch, variants, token);
    return result;
  }

  static Future<_OutlineExcerpt> _readExcerpt(
    BookWorkReading reading,
    int number,
    void Function(String) check,
    CancellationToken token,
  ) async {
    final chapter = reading.chapters[number - 1];
    if (!reading.canOpen(chapter)) {
      throw FormatException('第 $number 章缺少可用的离线正文');
    }
    final shown = await reading.read(chapter, token);
    final body = shown.body;
    final adopted = shown.adopted;
    if (body.trim().isEmpty) throw FormatException('第 $number 章缺少正文');
    check(chapter.title);
    final display = _chapterDisplay(reading, chapter, body);
    if (body.length <= 480) {
      return (
        number: number,
        chapter: chapter,
        adopted: adopted,
        opening: display.anchor(chapter.id, 0, body.length),
        ending: null,
      );
    }
    final openingEnd = versionTextBoundary(body, 320) ? 320 : 319;
    final endStart = body.length - 160;
    final endingStart = versionTextBoundary(body, endStart)
        ? endStart
        : endStart + 1;
    return (
      number: number,
      chapter: chapter,
      adopted: adopted,
      opening: display.anchor(chapter.id, 0, openingEnd),
      ending: display.anchor(chapter.id, endingStart, body.length),
    );
  }

  static VersionChapter _chapterDisplay(
    BookWorkReading reading,
    BookChapter chapter,
    String body,
  ) => workDraftChapter(reading.book.id, chapter.id, reading.scope, body);

  static Future<BookWorkTrialContext> _readFacts(
    BookWorkReading reading,
    BookWorkOutlineScope scope,
    CancellationToken token,
  ) async {
    final changes = await reading.adoptedChanges(
      scope.adoptedChapters,
      scope.first,
      token,
    );
    final facts = await reading.trialContext(
      scope.factsFrom,
      scope.last,
      token,
      adoptedChanges: changes,
      firstTargetChapter: scope.first,
    );
    if (facts.uncheckedLocked != 0) {
      throw const FormatException('请先核对本次提纲使用的锁定设定');
    }
    return facts;
  }

  static Future<void> _verifyHead(
    BookWorkReading reading,
    BookWorkBranch branch,
    BookChapterVariants variants,
    CancellationToken token,
  ) async {
    final head = branch.head;
    if (!reading.canEditStory ||
        head == null ||
        reading.live != (branch: branch.id, revision: head) ||
        await variants.editableWorkBranch(branch.id, head, token) != branch) {
      throw const FormatException('分支版本已变化，请重新准备阶段提纲');
    }
  }

  void check(String text) {
    _token.check();
    _checkReader(text);
    if (!reading.allowed) throw const ContentBlocked();
    reading.books.chapterPolicy.checkPrepared(reading.book, firstChapter, text);
  }

  Future<VersionAnchor> validateSource() async {
    check(recipe.material);
    check(facts.json);
    final variants = BookChapterVariants(
      reading.books,
      reading.book,
      firstChapter,
    );
    await _verifyHead(reading, branch, variants, _token);
    for (final part in _excerpts) {
      final body = await reading.read(part.chapter, _token);
      final display = _chapterDisplay(reading, part.chapter, body.body);
      if (body.adopted != part.adopted ||
          !display.resolves(part.opening) ||
          (part.ending != null && !display.resolves(part.ending!))) {
        throw const FormatException('所选章节已变化，请重新准备阶段提纲');
      }
    }
    final currentFacts = await _readFacts(reading, scope, _token);
    if (currentFacts.digest != facts.digest) {
      throw const FormatException('前文或设定已变化，请重新准备阶段提纲');
    }
    await _verifyHead(reading, branch, variants, _token);
    check(scope.direction);
    return anchor;
  }

  BookModelAuthorization authorization() => BookModelAuthorization(
    defaults: reading.books.modelBindings!,
    policy: reading.books.modelSharingPolicy!(),
    store: reading.books.store,
    book: reading.book,
    selection: anchor,
    checkScope: () => check(anchor.quote),
    validateSource: validateSource,
  );

  BookStoryEntry suggestion(String reply) => BookWorkOutline.decode(
    reply,
    first: scope.first,
    last: scope.last,
    check: check,
  );
}

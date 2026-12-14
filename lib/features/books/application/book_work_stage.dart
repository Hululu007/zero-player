import 'dart:convert';
import 'dart:math';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_prompt_template.dart';
import '../domain/book_story_entry.dart';
import '../domain/book_text_version.dart';
import '../domain/book_work_stage_checkpoint.dart';
import '../domain/book_work_stage_instructions.dart';
import 'book_chapter_variants.dart';
import 'book_model_authorization.dart';
import 'book_prompt_templates.dart';
import 'book_reading_assistant.dart';
import 'book_work_reading.dart';
import 'book_work_trial_context.dart';

typedef BookWorkStageRange = ({int first, int last, int factsFrom});
typedef BookWorkStageChapter = ({
  int number,
  BookChapter chapter,
  VersionAnchor anchor,
  BookWorkTrialContext facts,
});

/// The reader selects a subrange of the saved outline and earlier dependencies.
final class BookWorkStageScope {
  BookWorkStageScope({
    required this.range,
    required Map<int, Set<int>> dependencies,
    required this.budget,
    this.instructions = const BookWorkStageInstructions.empty(),
    this.carryPrevious = false,
    List<int> adoptedChapters = const [],
    this.previousStage,
    List<int> targets = const [],
    Map<int, Set<int>> retainedDependencies = const {},
    this.repairOf,
    this.allowOmittedRepairFacts = false,
  }) : dependencies = Map.unmodifiable({
         for (final item in dependencies.entries)
           item.key: List<int>.unmodifiable(item.value.toList()..sort()),
       }),
       retainedDependencies = Map.unmodifiable({
         for (final item in retainedDependencies.entries)
           if (item.value.isNotEmpty)
             item.key: List<int>.unmodifiable(item.value.toList()..sort()),
       }),
       adoptedChapters = List.unmodifiable(adoptedChapters.toList()..sort()),
       targets = List.unmodifiable(targets.toList()..sort());

  static const maxChapters = BookWorkStageCheckpoint.maxChapters;
  final BookWorkStageRange range;
  final Map<int, List<int>> dependencies;
  final BookAssistantBudget budget;
  final BookWorkStageInstructions instructions;
  // Retains the request shape of tasks created before explicit chapter selection.
  final bool carryPrevious;
  final List<int> adoptedChapters;
  final String? previousStage;
  final List<int> targets;
  final Map<int, List<int>> retainedDependencies;
  final String? repairOf;
  final bool allowOmittedRepairFacts;

  static BookWorkStageRange? suggestRange(
    BookWorkReading reading,
    StoryChapterWindow window,
  ) => reading
      .writingProgress(window.last!)
      .nextRange(window.first, window.last!);

  bool contains(int number) => targets.isEmpty
      ? number >= range.first && number <= range.last
      : targets.contains(number);

  int get chapterCount =>
      targets.isEmpty ? range.last - range.first + 1 : targets.length;

  String get chapterLabel {
    if (repairOf != null && range.first == range.last) {
      return '第 ${range.first} 章';
    }
    if (chapterCount == range.last - range.first + 1) {
      return '第 ${range.first}–${range.last} 章';
    }
    return '第 ${targets.join('、')} 章';
  }

  BookWorkStageScope withBudget(BookAssistantBudget limit) =>
      BookWorkStageScope(
        range: range,
        dependencies: {
          for (final item in dependencies.entries) item.key: item.value.toSet(),
        },
        budget: limit,
        instructions: instructions,
        carryPrevious: carryPrevious,
        adoptedChapters: adoptedChapters,
        previousStage: previousStage,
        targets: targets,
        retainedDependencies: {
          for (final item in retainedDependencies.entries)
            item.key: item.value.toSet(),
        },
        repairOf: repairOf,
        allowOmittedRepairFacts: allowOmittedRepairFacts,
      );

  Map<String, Object> toJson() => {
    'range': [range.first, range.last, range.factsFrom],
    'budget': [budget.requests, budget.characters],
    'links': [
      for (var number = range.first; number <= range.last; number++)
        predecessors(number),
    ],
    if (!instructions.isEmpty) 'instructions': instructions.toJson(),
    if (carryPrevious) 'carryPrevious': true,
    if (adoptedChapters.isNotEmpty) 'adoptedChapters': adoptedChapters,
    'previousStage': ?previousStage,
    if (targets.isNotEmpty) 'targets': targets,
    if (retainedDependencies.isNotEmpty)
      'retained': [
        for (final number in retainedDependencies.keys.toList()..sort())
          [number, retainedDependencies[number]!],
      ],
    'repairOf': ?repairOf,
    if (allowOmittedRepairFacts) 'allowOmittedRepairFacts': true,
  };

  factory BookWorkStageScope.fromJson(Map data) {
    final adopted = data['adoptedChapters'];
    final previousStage = data['previousStage'];
    final targets = data['targets'];
    final repairOf = data['repairOf'];
    if (data
        case {
          'range': [final int first, final int last, final int factsFrom],
          'budget': [final int requests, final int characters],
          'links': final List links,
        }
        when first >= 1 &&
            last >= first &&
            last - first < maxChapters &&
            (!data.containsKey('carryPrevious') ||
                data['carryPrevious'] is bool) &&
            (previousStage == null && !data.containsKey('previousStage') ||
                previousStage is String &&
                    BookWorkStageCheckpoint.isRevision(previousStage)) &&
            (adopted == null && !data.containsKey('adoptedChapters') ||
                adopted is List &&
                    adopted.length <= BookWorkTrialContext.maxAdoptedChapters &&
                    adopted.every((number) => number is int)) &&
            (targets == null && !data.containsKey('targets') ||
                targets is List &&
                    targets.isNotEmpty &&
                    targets.length <= maxChapters &&
                    targets.every((number) => number is int)) &&
            (repairOf == null && !data.containsKey('repairOf') ||
                repairOf is String &&
                    BookWorkStageCheckpoint.isRevision(repairOf)) &&
            (!data.containsKey('allowOmittedRepairFacts') ||
                data['allowOmittedRepairFacts'] == true) &&
            links.length == last - first + 1 &&
            links.every(
              (item) =>
                  item is List &&
                  item.length <= maxChapters &&
                  item.every((number) => number is int),
            )) {
      final budget = BookAssistantBudget(
        requests: requests,
        characters: characters,
      );
      final scope = BookWorkStageScope(
        range: (first: first, last: last, factsFrom: factsFrom),
        dependencies: {
          for (final (offset, item) in links.indexed)
            if ((item as List).isNotEmpty)
              first + offset: item.cast<int>().toSet(),
        },
        budget: budget,
        instructions: data.containsKey('instructions')
            ? BookWorkStageInstructions.fromJson(
                data['instructions'],
                last - first + 1,
              )
            : const BookWorkStageInstructions.empty(),
        carryPrevious: data['carryPrevious'] == true,
        adoptedChapters: (adopted as List?)?.cast<int>() ?? const [],
        previousStage: previousStage as String?,
        targets: (targets as List?)?.cast<int>() ?? const [],
        retainedDependencies: _decodeRetained(data),
        repairOf: repairOf as String?,
        allowOmittedRepairFacts: data['allowOmittedRepairFacts'] == true,
      );
      scope.validate((first: first, last: last), budget);
      return scope;
    }
    throw const FormatException('阶段写作任务范围损坏');
  }

  Iterable<int> get numbers sync* {
    if (targets.isNotEmpty) {
      yield* targets;
      return;
    }
    for (var number = range.first; number <= range.last; number++) {
      yield number;
    }
  }

  List<int> predecessors(int number) => dependencies[number] ?? const [];

  List<int> adoptedFor(int number) => [
    ...adoptedChapters,
    ...?retainedDependencies[number],
  ];

  static Map<int, Set<int>> _decodeRetained(Map data) {
    if (!data.containsKey('retained')) return const {};
    final raw = data['retained'];
    const invalid = FormatException('阶段写作任务的沿用章节损坏');
    if (raw is! List || raw.length > maxChapters) throw invalid;
    final result = <int, Set<int>>{};
    for (final item in raw) {
      if (item case [final int target, final List sources]
          when sources.isNotEmpty &&
              sources.length <= BookWorkTrialContext.maxAdoptedChapters &&
              sources.every((number) => number is int) &&
              sources.toSet().length == sources.length &&
              !result.containsKey(target)) {
        result[target] = sources.cast<int>().toSet();
      } else {
        throw invalid;
      }
    }
    return result;
  }

  void validate(StoryChapterWindow window, BookAssistantBudget limits) {
    final (:first, :last, :factsFrom) = range;
    if (window.last == null ||
        first < window.first ||
        last > window.last! ||
        first > last ||
        last - first + 1 > maxChapters ||
        factsFrom < 1 ||
        factsFrom > first) {
      throw const FormatException('请选择提纲内的 1–12 章，并核对设定起点');
    }
    if (adoptedChapters.length > BookWorkTrialContext.maxAdoptedChapters ||
        adoptedChapters.toSet().length != adoptedChapters.length ||
        adoptedChapters.any((number) => number < 1 || number >= first) ||
        carryPrevious && adoptedChapters.isNotEmpty) {
      throw const FormatException('前文改写只能来自本阶段起始章之前');
    }
    if (previousStage case final revision?
        when !BookWorkStageCheckpoint.isRevision(revision)) {
      throw const FormatException('请选择本阶段起始章之前的阶段汇总');
    }
    if (instructions.chapters.keys.any((number) => !contains(number))) {
      throw const FormatException('逐章目标只能用于本阶段所选章节');
    }
    if ((repairOf == null) != targets.isEmpty ||
        repairOf == null && allowOmittedRepairFacts ||
        repairOf != null && !BookWorkStageCheckpoint.isRevision(repairOf!) ||
        targets.isNotEmpty &&
            (targets.first != first ||
                targets.last != last ||
                targets.toSet().length != targets.length)) {
      throw const FormatException('重写范围与所选阶段不符');
    }
    for (final entry in dependencies.entries) {
      if (!contains(entry.key) ||
          entry.value.any((prior) => !contains(prior) || prior >= entry.key)) {
        throw const FormatException('依赖只能选择本次范围内更早的章节');
      }
    }
    _validateRetained();
    if (budget.requests < 1 ||
        budget.characters < 1 ||
        budget.requests > limits.requests ||
        budget.characters > limits.characters) {
      throw const FormatException('阶段用量必须在模型的次数和字符上限内');
    }
  }

  void _validateRetained() {
    for (final entry in retainedDependencies.entries) {
      final target = entry.key;
      if (repairOf == null ||
          !contains(target) ||
          entry.value.any(
            (prior) => prior < 1 || prior >= target || contains(prior),
          )) {
        throw const FormatException('沿用章节须为本次不重写的更早章节');
      }
      final selected = adoptedFor(target);
      if (selected.toSet().length != selected.length ||
          selected.length > BookWorkTrialContext.maxAdoptedChapters) {
        throw const FormatException('每章最多带入四个不同的前文章节');
      }
    }
  }
}

/// A pinned work edition and the verified material for all selected chapters.
final class BookWorkStagePlan {
  BookWorkStagePlan._(
    this.reading,
    this.branch,
    this.outline,
    this.scope,
    this.chapters,
    this.template,
    this._checkScope,
    this._lifetime,
    this.head,
  );

  final BookWorkReading reading;
  final BookWorkBranch branch;
  final BookWorkStoryNote outline;
  final BookWorkStageScope scope;
  final List<BookWorkStageChapter> chapters;
  final BookPromptTemplate? template;
  final void Function(String) _checkScope;
  final CancellationToken _lifetime;
  final String head;
  bool get historical => branch.head != head || !reading.canEditStory;

  late final String id = versionTextDigest(
    jsonEncode([
      branch.id,
      head,
      outline.entry.digest,
      template?.id,
      scope.range.factsFrom,
      if (scope.carryPrevious) 'carryPrevious',
      if (scope.adoptedChapters.isNotEmpty) scope.adoptedChapters,
      ?scope.previousStage,
      ?scope.repairOf,
      if (scope.allowOmittedRepairFacts) 'reviewedOmissions',
      if (!scope.instructions.isEmpty) scope.instructions.toJson(),
      for (final item in chapters)
        [
          item.number,
          item.anchor.displayVersion,
          item.facts.digest,
          scope.predecessors(item.number),
        ],
    ]),
  );

  static Future<BookWorkStagePlan> prepare({
    required BookWorkReading reading,
    required BookWorkBranch branch,
    required BookWorkStoryNote outline,
    required BookWorkStageScope scope,
    required BookAssistantBudget limits,
    required void Function(String) checkScope,
    required CancellationToken token,
    ({String head, String? template})? frozen,
    BookPromptOverride? templateOverride,
  }) async {
    final window = outline.entry.activeChapters;
    final head = frozen?.head ?? branch.head;
    if (frozen == null && !reading.canEditStory ||
        head == null ||
        reading.live != (branch: branch.id, revision: head) ||
        outline.entry.kind != BookStoryEntryKind.outline ||
        window == null ||
        window.last == null ||
        window.last! > reading.chapters.length) {
      throw const FormatException('请选择当前分支中带起止章的已保存提纲');
    }
    scope.validate(window, limits);
    if (scope.repairOf case final revision?) {
      reading.requireStageRepair(revision, scope.numbers);
    }
    void require() {
      token.check();
      checkScope(outline.entry.searchable);
      if (!reading.allowed) throw const ContentBlocked();
    }

    require();
    scope.instructions.checkText(checkScope);
    final contexts = await _prepareStageContexts(
      reading,
      outline,
      scope,
      checkScope,
      token,
    );

    final chapters = <BookWorkStageChapter>[];
    for (final (index, number) in scope.numbers.indexed) {
      final chapter = reading.chapters[number - 1];
      if (frozen == null) await _requireHead(reading, branch, chapter, token);
      final body = (await reading.read(chapter, token)).body;
      require();
      checkScope(body);
      if (body.trim().isEmpty ||
          body.length > BookReadingAssistant.maxQuoteLength) {
        throw FormatException('第 $number 章超过整章试写范围，可先只试写其中一段');
      }
      final facts = contexts[index];
      checkScope(facts.json);
      _requireRepairFacts(reading, scope, chapter, number, facts);
      final display = workDraftChapter(
        reading.book.id,
        chapter.id,
        reading.scope,
        body,
      );
      chapters.add((
        number: number,
        chapter: chapter,
        anchor: display.anchor(chapter.id, 0, body.length),
        facts: facts,
      ));
    }
    final templates = BookPromptTemplates.forBook(
      reading.books.store,
      reading.book,
    );
    const purpose = BookAssistantPurpose.creative;
    final template = frozen == null
        ? await templates.resolve(purpose, templateOverride, require)
        : await templates.byRevision(purpose, frozen.template, require);
    require();
    return BookWorkStagePlan._(
      reading,
      branch,
      outline,
      scope,
      List.unmodifiable(chapters),
      template,
      checkScope,
      token,
      head,
    );
  }

  static void _requireRepairFacts(
    BookWorkReading reading,
    BookWorkStageScope scope,
    BookChapter chapter,
    int number,
    BookWorkTrialContext facts,
  ) {
    if (scope.repairOf case final revision?
        when !scope.allowOmittedRepairFacts) {
      if (reading.missingRepairFacts(revision, chapter, {
        for (final fact in facts.facts)
          (chapter: fact.note.chapter.id, id: fact.note.entry.id),
      })) {
        throw FormatException('第 $number 章的变更设定未进入请求，请核对设定、查阅范围或明确允许省略');
      }
    }
  }

  static Future<List<BookWorkTrialContext>> _prepareStageContexts(
    BookWorkReading reading,
    BookWorkStoryNote outline,
    BookWorkStageScope scope,
    void Function(String) checkScope,
    CancellationToken token,
  ) async {
    final position = reading.chapterNumber(outline.chapter);
    if (position < 1) throw const FormatException('提纲所在章已变化');
    final first = scope.range.first;
    final factsFrom = scope.range.factsFrom;
    final previous =
        scope.carryPrevious &&
            factsFrom < first &&
            reading.canUseAdoptedChapter(first - 1, first)
        ? (await reading.adoptedChanges([first - 1], first, token)).single
        : null;
    final previousStage = scope.previousStage == null
        ? null
        : await reading.readStageCheckpoint(scope.previousStage!, first, token);
    final shared = await reading.adoptedChanges(
      scope.adoptedChapters,
      first,
      token,
    );
    final chapterAdoptions = <int, List<BookWorkAdoptedChange>>{
      for (final number in scope.retainedDependencies.keys)
        number: await reading.adoptedChanges(
          scope.adoptedFor(number),
          number,
          token,
        ),
    };
    final windows = [
      (first: position, through: max(scope.range.first, position)),
      for (final number in scope.numbers) (first: factsFrom, through: number),
    ];
    final contexts = <BookWorkTrialContext>[];
    await reading.visitStoryWindows(windows, token, (index, story) {
      if (index == 0) {
        _requireSavedOutline(story, outline);
        return;
      }
      final window = windows[index];
      final facts = reading.contextFromStory(
        story,
        window,
        previousAdoption: index == 1 ? previous : null,
        adoptedChanges: chapterAdoptions[window.through] ?? shared,
        previousStage: previousStage,
      );
      checkScope(facts.json);
      if (facts.uncheckedLocked != 0) {
        throw FormatException('请先核对第 ${window.through} 章所用的锁定设定');
      }
      contexts.add(facts);
    });
    return contexts;
  }

  static void _requireSavedOutline(
    BookWorkStoryIndex visible,
    BookWorkStoryNote outline,
  ) {
    if (!visible.notes.any(
      (item) =>
          item.chapter.id == outline.chapter.id &&
          item.entry.id == outline.entry.id &&
          item.entry.digest == outline.entry.digest,
    )) {
      throw const FormatException('提纲已变化，请重新打开当前分支');
    }
  }

  void check(BookWorkStageChapter item, String text) {
    _lifetime.check();
    _checkScope(outline.entry.searchable);
    _checkScope(text);
    if (!reading.allowed) throw const ContentBlocked();
    final books = reading.books;
    for (final instruction
        in scope.instructions.forChapter(item.number).values) {
      _checkScope(instruction);
      books.chapterPolicy.checkPrepared(
        reading.book,
        item.chapter,
        instruction,
      );
    }
    books.chapterPolicy.checkPrepared(reading.book, item.chapter, text);
  }

  void checkInstructions() {
    scope.instructions.checkText(_checkScope);
    _requirePreviousStage();
    if (scope.repairOf case final revision?) {
      reading.requireStageRepair(revision, scope.numbers);
    }
  }

  void _requirePreviousStage() {
    if (scope.previousStage case final revision?) {
      reading.requireStageContinuation(revision, scope.range.first);
    }
  }

  Future<void> revalidate(BookWorkStageChapter item) async {
    if (historical) throw const FormatException('分支版本已变化，请重新核对阶段稿');
    check(item, item.anchor.quote);
    await _requireHead(reading, branch, item.chapter, _lifetime);
    await verifyPinned(item);
  }

  Future<void> verifyPinned(BookWorkStageChapter item) async {
    check(item, item.anchor.quote);
    check(item, item.facts.json);
    if (scope.previousStage case final revision?) {
      await reading.readStageCheckpoint(revision, scope.range.first, _lifetime);
    }
    final selected = item.facts.adoptedChanges;
    if (selected.isNotEmpty) {
      final current = await reading.adoptedChanges(
        scope.adoptedFor(item.number),
        item.number,
        _lifetime,
      );
      if (current.length != selected.length ||
          current.indexed.any((entry) => selected[entry.$1] != entry.$2)) {
        throw const FormatException('前文改写已变化，请重新准备');
      }
    }
    final body = (await reading.read(item.chapter, _lifetime)).body;
    final display = workDraftChapter(
      reading.book.id,
      item.chapter.id,
      reading.scope,
      body,
    );
    if (!display.resolves(item.anchor)) {
      throw const FormatException('阶段正文已变化，请重新准备');
    }
    check(item, body);
  }

  Future<bool> hasEditableHead(CancellationToken token) async {
    final item = chapters.first;
    check(item, item.anchor.quote);
    final variants = BookChapterVariants(
      reading.books,
      reading.book,
      item.chapter,
    );
    try {
      return await variants.editableWorkBranch(branch.id, head, token) ==
          branch;
    } on FormatException {
      return false;
    }
  }

  BookModelAuthorization authorization(
    BookWorkStageChapter item, {
    bool readOnly = false,
  }) {
    final books = reading.books;
    return BookModelAuthorization(
      defaults: books.modelBindings!,
      policy: books.modelSharingPolicy!(),
      store: books.store,
      book: reading.book,
      selection: item.anchor,
      checkScope: () {
        check(item, item.anchor.quote);
        _requirePreviousStage();
      },
      validateSource: () async {
        if (readOnly) {
          await verifyPinned(item);
        } else {
          await revalidate(item);
        }
        return item.anchor;
      },
    );
  }

  static Future<void> _requireHead(
    BookWorkReading reading,
    BookWorkBranch expected,
    BookChapter chapter,
    CancellationToken token,
  ) async {
    final current = await BookChapterVariants(
      reading.books,
      reading.book,
      chapter,
    ).editableWorkBranch(expected.id, expected.head!, token);
    if (current != expected) {
      throw const FormatException('分支版本已变化，请重新核对阶段稿');
    }
  }
}

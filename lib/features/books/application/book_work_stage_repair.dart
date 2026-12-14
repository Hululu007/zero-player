import 'dart:math';

import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../domain/book_assistant.dart';
import '../domain/book_prompt_template.dart';
import '../domain/book_story_entry.dart';
import '../domain/book_work_stage_instructions.dart';
import 'book_work_reading.dart';
import 'book_work_stage.dart';
import 'book_work_stage_tasks.dart';

/// Rebuilds a stage from the branch's current text and the visible impact list.
final class BookWorkStageRepair {
  BookWorkStageRepair._(
    this.stage,
    this.seed,
    this.original,
    this.previousStageNeedsReview,
  );

  final BookWorkStageView stage;
  final BookWorkStageScope seed;
  final BookWorkStageTask? original;

  List<int> get kept =>
      stage.chapters.where((number) => !seed.contains(number)).toList();
  BookPromptOverride? get prompt =>
      original == null ? null : (revision: original!.template);
  final bool previousStageNeedsReview;

  bool fits(BookStoryEntry outline) {
    final window = outline.activeChapters;
    return window?.last != null &&
        window!.first <= seed.range.first &&
        window.last! >= seed.range.last;
  }

  static Future<BookWorkStageRepair> prepare(
    BookWorkReading reading,
    String revision,
    int before,
    BookAssistantBudget limits,
    void Function(String) check,
    CancellationToken token,
  ) async {
    token.check();
    check(reading.book.title);
    final stage = reading.stageCheckpoint(revision, before);
    if (stage == null || !reading.canEditStory) throw const ContentBlocked();
    final original = await BookWorkStageTasks(
      reading.books.store,
    ).adoptedAt(reading.book, revision, () => check(reading.book.title));
    token.check();
    check(reading.book.title);
    final source = original?.scope;
    final affected = stage.repairChapters.toSet();
    final updated = stage.changedMemberNumbers.toSet();
    // Older checkpoints kept dependencies only in their local task. Follow
    // those links when the task still exists, while keeping manual edits.
    for (final number in stage.liveMembers) {
      if (source
              ?.predecessors(number)
              .any(
                (prior) => affected.contains(prior) || updated.contains(prior),
              ) ==
          true) {
        affected.add(number);
      }
    }
    final targets = affected.toList()..sort();
    if (targets.isEmpty) {
      throw const FormatException('此阶段没有仍待重写的采用章');
    }
    reading.requireStageRepair(revision, targets);
    final recorded = reading.repairDependencies(revision, before);
    final seed = _seed(reading, stage, targets, source, recorded, limits);
    seed.instructions.checkText(check);
    return BookWorkStageRepair._(
      stage,
      seed,
      original,
      (source?.previousStage ?? recorded.previousStage) != null &&
          seed.previousStage == null,
    );
  }

  static BookWorkStageScope _seed(
    BookWorkReading reading,
    BookWorkStageView stage,
    List<int> targets,
    BookWorkStageScope? source,
    BookWorkStageDependencies recorded,
    BookAssistantBudget limits,
  ) {
    final first = targets.first;
    final factsFrom = stage.factChanges.fold(
      min(first, source?.range.factsFrom ?? max(1, first - 1)),
      (oldest, issue) => min(oldest, issue.chapter),
    );
    final shared = (source?.adoptedChapters ?? recorded.shared)
        .where((number) => reading.canUseAdoptedChapter(number, first))
        .toList(growable: false);
    final retained = <int, Set<int>>{};
    final dependencies = <int, Set<int>>{};
    for (final target in targets) {
      final predecessors = {
        ...?recorded.chapters[target],
        ...?source?.predecessors(target),
        ...?source?.retainedDependencies[target],
      };
      final followed = predecessors.where(targets.contains).toSet();
      final kept = predecessors
          .where(
            (number) => !targets.contains(number) && !shared.contains(number),
          )
          .toSet();
      if (followed.isNotEmpty) dependencies[target] = followed;
      if (kept.isNotEmpty) retained[target] = kept;
    }
    final previous = source?.previousStage ?? recorded.previousStage;
    return BookWorkStageScope(
      range: (first: first, last: targets.last, factsFrom: factsFrom),
      targets: targets,
      repairOf: stage.revision,
      dependencies: dependencies,
      retainedDependencies: retained,
      adoptedChapters: shared,
      previousStage:
          previous != null &&
              reading.stageCheckpoint(previous, first)?.current == true
          ? previous
          : null,
      instructions: BookWorkStageInstructions(
        stage: source?.instructions.stage ?? '',
        chapters: {
          for (final number in targets)
            number: ?source?.instructions.chapters[number],
        },
      ),
      budget: BookAssistantBudget(
        requests: min(
          limits.requests,
          max(targets.length, source?.budget.requests ?? 0),
        ),
        characters: min(
          limits.characters,
          source?.budget.characters ?? limits.characters,
        ),
      ),
    );
  }
}

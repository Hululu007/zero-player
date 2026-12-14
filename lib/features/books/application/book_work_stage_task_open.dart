import 'dart:math';

import '../../../core/network/cancellation_token.dart';
import '../domain/book_assistant.dart';
import 'book_chapter_variants.dart';
import 'book_work_reading.dart';
import 'book_work_stage.dart';
import 'book_work_stage_tasks.dart';

/// Rebuilds the recipe from its retained branch revision and frozen template.
/// Opening the current head is an explicit request to assemble a new recipe.
Future<BookWorkStagePlan> openBookWorkStageTask(
  BookChapterVariants versions,
  BookWorkStageTask task, {
  required BookAssistantBudget limits,
  required void Function(String) check,
  required CancellationToken token,
  bool current = false,
}) async {
  final saved = current ? null : task.head;
  final source = await versions.openWorkVersion(task.branchId, saved, token);
  final reading = BookWorkReading.fromWork(
    variants: versions,
    branch: source.branch,
    revision: source.revision,
    edition: source.edition,
  );
  final chapterPosition = reading.chapters.indexWhere(
    (item) => item.id == task.outlineChapter,
  );
  if (chapterPosition < 0 || !reading.allowed) {
    throw const FormatException('任务所用的提纲所在章不可用');
  }
  token.check();
  final from = chapterPosition + 1;
  final through = max(
    from,
    min(task.scope.range.first, reading.chapters.length),
  );
  final notes = (await reading.storyIndex(from, through, token)).notes;
  final outline = notes
      .where(
        (item) =>
            item.entry.id == task.outlineId &&
            item.chapter.id == task.outlineChapter,
      )
      .firstOrNull;
  if (outline == null) throw const FormatException('此版本没有任务所用的提纲，请从阅读器重新选择');
  final plan = await BookWorkStagePlan.prepare(
    reading: reading,
    branch: source.branch,
    outline: outline,
    scope: task.scope,
    limits: limits,
    checkScope: check,
    token: token,
    frozen: current ? null : (head: task.head, template: task.template),
  );
  if (!current && plan.id != task.planId) {
    throw const FormatException('阶段任务的正文或设定指纹已变化，需重新准备');
  }
  return plan;
}

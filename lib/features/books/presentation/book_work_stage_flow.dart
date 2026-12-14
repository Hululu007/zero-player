import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../application/book_chapter_variants.dart';
import '../application/book_work_stage.dart';
import '../application/book_work_stage_run.dart';
import '../application/book_work_stage_tasks.dart';
import 'book_chapter_version_dialog.dart';
import 'book_model_preflight_dialog.dart';

Future<BookWorkBranch?> showPreparedBookWorkStage(
  BuildContext context,
  BookWorkStagePlan plan, {
  required CancellationToken lifetime,
  required Listenable changes,
  required bool Function() allowed,
  required Future<bool> Function() canDispatch,
  BookWorkStageTask? task,
  int? browseThrough,
  ValueChanged<BookWorkStageRun>? reprepare,
}) async {
  final books = plan.reading.books;
  final assistant = books.configuredAssistant!;
  final items = plan.chapters;
  final authorization = plan.authorization(
    items.first,
    readOnly: plan.historical || task?.adopted != null,
  );
  if (task != null) {
    final current = await authorization.inspect(ModelScene.rewrite);
    if (current.binding?.choice.signature != task.provider) {
      throw const FormatException('原任务的模型配置已变化，请恢复原配置后回查');
    }
  }
  if (!context.mounted || !allowed()) return null;
  final binding = await showBookModelPreflight(
    context,
    authorization: authorization,
    chapter: plan.scope.chapterLabel,
    selectionLength: items.fold<int>(
      0,
      (sum, item) => sum + item.anchor.quote.length,
    ),
    selectionLabel: '所选章节正文',
    changes: changes,
    allowed: allowed,
    initialScene: ModelScene.rewrite,
    fixedScene: true,
    canPrepare: (binding) =>
        (task == null || task.provider == binding.binding?.choice.signature) &&
        assistant.supports(binding, storyContext: items.first.facts),
  );
  if (binding == null || !context.mounted || !allowed()) return null;
  void check() {
    lifetime.check();
    if (!allowed()) throw const RequestCancelled();
    authorization.checkAllowed(binding);
  }

  final saved =
      task ??
      await BookWorkStageTasks(
        books.store,
      ).begin(plan, binding, check, browseThrough: browseThrough);
  if (!context.mounted || !allowed()) return null;
  return showBookWorkStageRun(
    context,
    run: BookWorkStageRun(plan, binding, assistant, task: saved),
    lifetime: lifetime,
    changes: changes,
    canDispatch: canDispatch,
    reprepare: reprepare,
  );
}

import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/protected_book_export.dart';
import '../application/book_chapter_variants.dart';
import '../application/book_reading_assistant.dart'
    show BookConfiguredRequestState, BookReadingAssistant;
import '../application/book_work_outline_plan.dart';
import '../application/book_work_reading.dart';
import '../application/book_work_stage.dart';
import '../application/book_work_stage_repair.dart';
import '../application/book_work_stage_run.dart';
import '../application/book_work_stage_tasks.dart';
import '../application/book_work_story_lookup.dart';
import '../data/book_offline_export.dart';
import '../data/books_repository.dart';
import '../data/local_book_library.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_prompt_template.dart';
import '../domain/book_search.dart' show BookStoryQuery;
import '../domain/book_story_entry.dart';
import '../domain/book_story_candidate.dart';
import '../domain/book_text_version.dart';
import '../domain/book_work_archive.dart';
import '../domain/book_work_stage_instructions.dart';
import '../domain/book_work_stage_checkpoint.dart';
import 'book_export_format_dialog.dart';
import 'book_chapter_translation_dialog.dart' show showBookAssistantUsageLimits;
import 'book_rewrite_adopted_chapters.dart';
import 'book_rewrite_prompt_picker.dart';
import 'book_rewrite_workflow.dart';
import 'book_work_stage_history_dialog.dart';

part 'book_story_notes_dialog.dart';
part 'book_story_dependency_fields.dart';
part 'book_work_archive_dialog.dart';
part 'book_work_branch_dialog.dart';
part 'book_work_draft_dialog.dart';
part 'book_work_draft_facts_dialog.dart';
part 'book_work_management_dialog.dart';
part 'book_work_merge_dialog.dart';
part 'book_work_stage_dialog.dart';
part 'book_work_stage_redo_dialog.dart';
part 'book_work_stage_scope_dialog.dart';
part 'book_work_outline_scope_dialog.dart';
part 'book_ai_writing_plans.dart';
part 'book_work_story_dialog.dart';
part 'book_work_story_reasons.dart';
part 'book_work_story_impact_dialog.dart';
part 'book_work_story_candidates.dart';

typedef OpenWorkReading = Future<void> Function(BuildContext, BookWorkReading);

Future<bool> adoptBookChapterDraft(
  BuildContext context, {
  required BookChapterVariants variants,
  required VersionAnchor anchor,
  required int start,
  required int end,
  required String text,
  required CancellationToken token,
  required bool Function() allowed,
  required Listenable accessChanges,
}) async {
  final branches = (await variants.branches(
    token,
  )).where((branch) => start == branch.start && end == branch.end).toList();
  if (!context.mounted || !allowed()) return false;
  final choice = await showDialog<({String name, BookChapterBranch? branch})>(
    context: context,
    builder: (_) =>
        _versionAccess(allowed, accessChanges, _AdoptionDialog(branches)),
  );
  if (!context.mounted || !allowed() || choice == null) return false;
  final branch = choice.branch;
  await variants.adopt(
    anchor: anchor,
    start: start,
    end: end,
    name: choice.name,
    text: text,
    token: token,
    branchId: branch?.id,
    expectedHead: branch?.revisions.last,
  );
  return true;
}

Future<void> showBookChapterVersions(
  BuildContext context, {
  required BookChapterVariants variants,
  required List<BookChapter> catalog,
  required CancellationToken token,
  required bool Function() allowed,
  required Listenable accessChanges,
  required OpenWorkReading openReading,
}) async {
  final branches = await variants.branches(token, includeEarlier: true);
  if (!context.mounted || !allowed()) return;
  final selection = await showDialog<Object>(
    context: context,
    builder: (dialog) => _versionAccess(
      allowed,
      accessChanges,
      AlertDialog(
        constraints: const BoxConstraints(maxWidth: 880),
        insetPadding: const EdgeInsets.all(12),
        title: const Text('本章版本'),
        scrollable: true,
        content: SizedBox(
          width: 820,
          child: branches.isEmpty
              ? const Text('本章还没有分支。可从正文选区开始试写。')
              : Column(
                  children: [
                    for (final branch in branches)
                      ExpansionTile(
                        title: Text(branch.name),
                        subtitle: branch.historical
                            ? const Text('已固定旧底本')
                            : null,
                        children: [
                          for (
                            var index = branch.revisions.length - 1;
                            index >= 0;
                            index--
                          )
                            ListTile(
                              title: Text('版本 ${index + 1}'),
                              trailing: index == branch.revisions.length - 1
                                  ? const Icon(
                                      Icons.check_circle_outline,
                                      semanticLabel: '当前修订',
                                    )
                                  : null,
                              onTap: () => Navigator.pop(dialog, (
                                branch,
                                branch.revisions[index],
                              )),
                            ),
                        ],
                      ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('全书分支'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('关闭'),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted || !allowed() || selection == null) return;
  if (selection == true) {
    await showBookWorkBranches(
      context,
      variants: variants,
      catalog: catalog,
      token: token,
      allowed: allowed,
      accessChanges: accessChanges,
      openReading: openReading,
    );
    return;
  }
  final (branch, revision) = selection as (BookChapterBranch, String);
  await _inspectChapterRevision(
    context,
    variants: variants,
    catalog: catalog,
    branch: branch,
    revision: revision,
    token: token,
    allowed: allowed,
    accessChanges: accessChanges,
  );
}

Future<void> _inspectChapterRevision(
  BuildContext context, {
  required BookChapterVariants variants,
  required List<BookChapter> catalog,
  required BookChapterBranch branch,
  required String revision,
  required CancellationToken token,
  required bool Function() allowed,
  required Listenable accessChanges,
}) async {
  final text = await variants.read(
    branchId: branch.id,
    revision: revision,
    token: token,
  );
  if (!context.mounted || !allowed()) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _versionAccess(
      allowed,
      accessChanges,
      _VersionCompare(
        branch.name,
        text.original,
        text.modified,
        saveVersion: (format, open) async {
          final current = await variants.read(
            branchId: branch.id,
            revision: revision,
            token: token,
          );
          return BookOfflineExport(variants.books).save(
            variants.book,
            catalog,
            token,
            visible: () => open() && allowed(),
            textFormat: format,
            version: (
              label: branch.name,
              chapters: [
                (
                  chapterId: variants.chapter.id,
                  sourceDigest: current.sourceDigest,
                  proofFingerprint: current.proofFingerprint,
                  original: current.original,
                  modified: current.modified,
                ),
              ],
            ),
          );
        },
        includeInWork: (dialog) => _includeWorkChapter(
          dialog,
          variants: variants,
          chapterBranch: branch,
          chapterRevision: revision,
          token: token,
          allowed: allowed,
          accessChanges: accessChanges,
        ),
        showStory: !branch.historical && revision == branch.revisions.last
            ? (dialog) => showDialog<void>(
                context: dialog,
                builder: (_) => _versionAccess(
                  allowed,
                  accessChanges,
                  _StoryNotesDialog(
                    variants,
                    branch.id,
                    revision,
                    token,
                    allowed,
                    accessChanges,
                  ),
                ),
              )
            : null,
      ),
    ),
  );
}

Widget _versionAccess(
  bool Function() allowed,
  Listenable changes,
  Widget child,
) => ListenableBuilder(
  listenable: changes,
  child: child,
  builder: (context, content) {
    if (allowed()) return content!;
    final route = ModalRoute.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
    return const SizedBox.shrink();
  },
);

final class _AdoptionDialog extends StatefulWidget {
  const _AdoptionDialog(this.branches);
  final List<BookChapterBranch> branches;
  @override
  State<_AdoptionDialog> createState() => _AdoptionDialogState();
}

final class _AdoptionDialogState extends State<_AdoptionDialog> {
  final _name = TextEditingController();
  BookChapterBranch? _branch;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('采用试写'),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.branches.isNotEmpty)
          DropdownButtonFormField<BookChapterBranch>(
            isExpanded: true,
            initialValue: _branch,
            hint: const Text('新建分支'),
            items: [
              const DropdownMenuItem(value: null, child: Text('新建分支')),
              for (final branch in widget.branches)
                DropdownMenuItem(
                  value: branch,
                  child: Text(branch.name, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (branch) => setState(() => _branch = branch),
          ),
        if (_branch == null)
          TextField(
            controller: _name,
            maxLength: 80,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: '分支名称'),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _branch == null && _name.text.trim().isEmpty
            ? null
            : () => Navigator.pop(context, (
                name: _branch?.name ?? _name.text,
                branch: _branch,
              )),
        child: const Text('采用'),
      ),
    ],
  );
}

final class _VersionCompare extends StatefulWidget {
  const _VersionCompare(
    this.name,
    this.original,
    this.modified, {
    this.saveVersion,
    this.showStory,
    this.includeInWork,
    this.readEdition,
  });
  final String name, original, modified;
  final Future<int> Function(BookTextExportFormat, bool Function())?
  saveVersion;
  final Future<void> Function(BuildContext)? showStory;
  final Future<bool> Function(BuildContext)? includeInWork;
  final Future<void> Function(BuildContext)? readEdition;
  @override
  State<_VersionCompare> createState() => _VersionCompareState();
}

final class _VersionCompareState extends State<_VersionCompare> {
  bool _original = false;
  bool _saving = false;
  String? _message;

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      final format = await chooseOfflineBookExportFormat(
        context,
        BookKind.text,
        title: '另存选定版本',
        description: '按目录组装全部章节。请先下载缺少的章节。',
      );
      if (!mounted || format == null) return;
      final count = await widget.saveVersion!(format, () => mounted);
      _feedback('已保存 $count 章');
    } on BookExportCancelled {
      return;
    } on RequestCancelled {
      return;
    } on BookExportCleanupFailure catch (error) {
      _feedback(error.message);
    } on BookExportInterrupted catch (error) {
      _feedback(error.message);
    } on FormatException catch (error) {
      _feedback(error.message);
    } on Exception {
      _feedback('暂时无法导出选定版本');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _feedback(String message) {
    if (mounted) setState(() => _message = message);
  }

  Future<void> _include() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      if (await widget.includeInWork!(context)) _feedback('已加入全书分支');
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      _feedback(error.message);
    } on Exception {
      _feedback('暂时无法加入全书分支');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    constraints: const BoxConstraints(maxWidth: 1024),
    insetPadding: const EdgeInsets.all(12),
    title: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis),
    scrollable: true,
    content: SizedBox(
      width: 960,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('分支正文')),
              ButtonSegment(value: true, label: Text('原作正文')),
            ],
            selected: {_original},
            onSelectionChanged: (value) =>
                setState(() => _original = value.single),
          ),
          const SizedBox(height: 12),
          SelectableText(_original ? widget.original : widget.modified),
          if (_message case final message?) Text(message),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('关闭'),
      ),
      if (widget.showStory != null)
        TextButton(
          onPressed: _saving ? null : () => widget.showStory!(context),
          child: const Text('设定与提纲'),
        ),
      if (widget.includeInWork != null)
        TextButton(
          onPressed: _saving ? null : _include,
          child: const Text('加入全书分支'),
        ),
      if (widget.saveVersion != null)
        FilledButton.tonal(
          onPressed: _saving ? null : _save,
          child: const Text('另存为文件'),
        ),
      if (widget.readEdition case final read?)
        FilledButton(
          onPressed: _saving ? null : () => read(context),
          child: const Text('阅读此版本'),
        ),
    ],
  );
}

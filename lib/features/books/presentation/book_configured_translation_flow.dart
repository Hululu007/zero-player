import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/platform_services.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../supervision/presentation/sensitive_action.dart';
import '../application/book_configured_chapter_translation.dart';
import '../application/book_chapter_translation.dart';
import '../application/book_model_authorization.dart';
import '../application/book_reading_snapshot.dart';
import '../application/book_text_model_request.dart';
import '../application/book_translation_settings.dart';
import '../application/book_translation_tasks.dart';
import '../application/book_whole_translation.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_translation_dependencies.dart';
import 'book_adopted_translation_flow.dart';
import 'book_chapter_translation_dialog.dart';
import 'book_configured_translation_review.dart';
import 'book_model_preflight_dialog.dart';
import 'book_translation_dependencies_dialog.dart';
import 'book_translation_task_list.dart';
import 'book_translation_terminology_dialog.dart';

typedef AdoptConfiguredChapter =
    Future<void> Function(
      BookModelPreflight,
      BookTranslationTask,
      String,
      List<BookTranslationBlock>,
      CancellationToken,
    );

Future<bool> canDispatchBookModelWork(
  PlatformServices? platform,
  bool Function() foreground,
) async {
  if (!foreground()) throw const RequestCancelled();
  final metered =
      await (platform?.isMetered() ??
          (defaultTargetPlatform == TargetPlatform.android
              ? PlatformServices.queryMeteredConnection()
              : Future.value(false)));
  if (!foreground()) throw const RequestCancelled();
  return !metered;
}

Future<void> showConfiguredBookTranslation(
  BuildContext context, {
  required BookConfiguredChapterTranslation scope,
  int? sourceLength,
  required Listenable accessChanges,
  required Future<bool> Function() canDispatch,
  BookTranslationTask? previous,
  String? initialLanguage,
  BookConfiguredWholeTranslation? whole,
  AdoptConfiguredChapter? adopter,
  ReadAlignedSpeech? Function(bool Function(), Listenable)? speech,
}) async {
  final providers = await BookConfiguredChapterTranslation.resolveProviders(
    scope.books,
    scope.book,
    () {
      scope.reader.check();
      if (!scope.allowed()) throw const RequestCancelled();
    },
  );
  if (!context.mounted || !scope.allowed()) return;
  final scenes = [
    for (final entry in providers.entries)
      if (previous == null || previous.providerId == entry.value.id) entry.key,
  ];
  if (scenes.isEmpty) {
    throw const FormatException('请先绑定可用的翻译配置');
  }
  final title = whole == null ? scope.chapter.title : scope.book.title;
  final plan = await showBookModelPreflight(
    context,
    authorization: scope.authorization,
    chapter: title,
    selectionLength: whole == null ? sourceLength : null,
    selectionLabel: whole == null
        ? '章节原文'
        : '全书已下载 · ${whole.chapters.length} 章',
    initialScene: scenes.first,
    fixedScene: scenes.length == 1,
    scenes: scenes,
    changes: accessChanges,
    allowed: scope.allowed,
    canPrepare: (plan) =>
        scope.assistant.supports(plan) &&
        (previous == null ||
            previous.providerId ==
                configuredTranslationProvider(plan.binding)?.id),
  );
  if (plan == null || !context.mounted || !scope.allowed()) return;
  await _ConfiguredBookTranslation(
    scope,
    plan,
    whole,
    title,
    accessChanges,
    canDispatch,
    previous,
  ).show(
    context,
    initialLanguage: initialLanguage,
    adopter: adopter,
    speech: speech,
  );
}

final class _ConfiguredBookTranslation {
  _ConfiguredBookTranslation(
    this.scope,
    this.plan,
    this.whole,
    this.title,
    Listenable accessChanges,
    this.canDispatch,
    this.saved,
  ) {
    changes = Listenable.merge([accessChanges, scope.policy, _valid]);
  }

  final BookConfiguredChapterTranslation scope;
  final BookModelPreflight plan;
  final BookConfiguredWholeTranslation? whole;
  final String title;
  final Future<bool> Function() canDispatch;
  final _valid = ValueNotifier(true);
  late final Listenable changes;
  BookTranslationTask? saved;
  var _dependencies = BookTranslationDependencies.empty;
  bool _listening = true;
  bool get _online => plan.scene == ModelScene.onlineTranslation;

  bool current() {
    if (!_listening || !_valid.value) return false;
    try {
      scope.check(plan);
      return true;
    } on Exception {
      return false;
    }
  }

  Future<void> show(
    BuildContext context, {
    String? initialLanguage,
    AdoptConfiguredChapter? adopter,
    ReadAlignedSpeech? Function(bool Function(), Listenable)? speech,
  }) async {
    final updates = scope.books.store.db.changesFor(const {'app_meta'}).listen((
      _,
    ) {
      if (!current()) return;
      final validation = whole?.validate(plan) ?? scope.validate(plan);
      unawaited(
        validation.then<void>(
          (_) {},
          onError: (Object _) {
            if (_listening) _valid.value = false;
          },
        ),
      );
    });
    final previous = saved;
    try {
      await showBookChapterTranslation(
        context,
        scopeTitle: title,
        chapterCount: whole?.chapters.length ?? 1,
        provider: plan.binding!.service!.label,
        initialLanguage: previous?.language ?? _initialTarget(initialLanguage),
        initialSourceLanguage: previous?.sourceLanguage,
        lockLanguage: previous != null,
        configured: true,
        online: _online,
        usage: () => scope.usage(plan),
        limitCeiling: scope.assistant.budget,
        setLimits: (limits) => _changeLimits(context, limits),
        estimate: (languages, token) async =>
            (await _prepare(languages, token)).remaining,
        allowed: current,
        accessChanges: changes,
        adopt: whole == null && adopter != null
            ? (_, blocks, token) {
                final task = saved;
                if (task == null) throw const RequestCancelled();
                return adopter(plan, task, task.language, blocks, token);
              }
            : null,
        viewCompleted: whole == null ? null : _openCompletedChapter,
        reviewTerms: whole == null ? null : _reviewTerms,
        editDependencies: _online || whole == null || whole!.chapters.length < 2
            ? null
            : _editDependencies,
        readAloud: speech?.call(current, changes),
        run: _reviewAndRun,
      );
    } finally {
      _listening = false;
      await updates.cancel();
      _valid.dispose();
    }
  }

  String _initialTarget(String? value) {
    if (!_online) return value ?? '简体中文';
    if (value != null) {
      try {
        return BookAzureTranslationRequest.languageCode(value);
      } on FormatException {
        // A previous AI target may be expressed as a language name.
      }
    }
    return BookAzureTranslationRequest.defaultTarget;
  }

  BookTranslationTask? _matching(BookTranslationLanguages languages) {
    final task = saved;
    if (task == null) return null;
    final target = _online
        ? BookAzureTranslationRequest.languageCode(languages.target)
        : languages.target.trim();
    final source = _online
        ? BookAzureTranslationRequest.sourceCode(languages.source)
        : null;
    return task.language == target && task.sourceLanguage == source
        ? task
        : null;
  }

  Future<ConfiguredTranslationDraft> _prepare(
    BookTranslationLanguages languages,
    CancellationToken token,
  ) {
    final matching = _matching(languages);
    return whole?.preview(
          plan,
          languages.target,
          token,
          previous: matching,
          sourceLanguage: languages.source,
          dependencies: matching?.dependencies ?? _dependencies,
        ) ??
        scope.preview(
          plan,
          languages.target,
          token,
          previous: matching,
          sourceLanguage: languages.source,
        );
  }

  Future<bool> _editDependencies(
    BuildContext dialog,
    BookTranslationLanguages languages,
  ) async {
    final matching = _matching(languages);
    bool chapterAllowed(BookChapter chapter) {
      try {
        scope.books.requireBook(scope.book, chapter);
        return true;
      } on Exception {
        return false;
      }
    }

    final selected = await showBookTranslationDependencies(
      dialog,
      chapters: whole!.chapters,
      initial: matching?.dependencies ?? _dependencies,
      readOnly: matching != null,
      changes: changes,
      allowed: current,
      chapterAllowed: chapterAllowed,
    );
    if (selected == null || !current()) return false;
    _dependencies = selected;
    return true;
  }

  Future<bool?> _reviewAndRun(
    BuildContext dialog,
    BookTranslationLanguages languages,
    CancellationToken token,
    ValueChanged<BookTranslationProgress> report,
  ) async {
    final draft = await _prepare(languages, token);
    if (!dialog.mounted || !current()) return null;
    final accepted = await showBookConfiguredTranslationReview(
      dialog,
      draft,
      scopeTitle: title,
      allowed: () => current() && !token.isCancelled,
      changes: changes,
    );
    if (accepted != true || !current()) return null;
    void started(BookTranslationTask task) => saved = task;
    return switch (draft) {
      ConfiguredChapterDraft() => scope.run(
        draft,
        token,
        canDispatch: canDispatch,
        report: report,
        started: started,
      ),
      ConfiguredWholeDraft() => whole!.run(
        draft,
        token,
        canDispatch: canDispatch,
        report: report,
        started: started,
      ),
    };
  }

  Future<CompletedTranslationView?> _openCompletedChapter(
    BuildContext dialog,
    BookTranslationLanguages languages,
    CancellationToken token,
  ) async {
    final translation = whole!;
    final task = await _completedTask(dialog, languages, token);
    if (task == null || !dialog.mounted || !current()) return null;
    final chapter = await selectCompletedTranslationChapter(
      dialog,
      chapters: translation.chapters.take(task.completedChapters).toList(),
      allowed: () => current() && !token.isCancelled,
      changes: changes,
    );
    if (chapter == null || !current()) return null;
    final result = await translation.readChapter(plan, task, chapter, token);
    return (
      result: result,
      adopt: (caller) async {
        final adopted = await translation.adoptChapter(plan, result, caller);
        return (dialog, active) => _openAdoptedChapter(
          dialog,
          result.progress.chapter,
          task.language,
          adopted,
          active,
        );
      },
    );
  }

  Future<void> _openAdoptedChapter(
    BuildContext dialog,
    BookChapter chapter,
    String language,
    BookReadingSnapshot adopted,
    CancellationToken token,
  ) async {
    await openAdoptedChapterTranslations(
      dialog,
      books: scope.books,
      book: scope.book,
      chapter: chapter,
      body: adopted.body,
      initialLanguage: language,
      lifetime: token,
      allowed: () => current() && !token.isCancelled,
      accessChanges: changes,
      readBody: (active, require) async {
        await scope.authorization.validateAllowed(plan);
        require();
        final current = await BookReadingSnapshotReader(
          scope.books,
        ).read(scope.book, chapter, active);
        require();
        if (current.chapter.displayVersion != adopted.chapter.displayVersion) {
          throw const FormatException('正文显示版本已变化，请重新打开本章');
        }
        return current.body;
      },
    );
  }

  Future<void> _reviewTerms(
    BuildContext dialog,
    BookTranslationLanguages languages,
    CancellationToken token,
  ) async {
    final translation = whole!;
    final task = await _completedTask(dialog, languages, token);
    if (task == null || !dialog.mounted || !current()) return;
    final review = await translation.reviewTerminology(plan, task, token);
    token.check();
    if (!dialog.mounted || !current()) return;
    await showBookTerminologyReview(
      dialog,
      chapters: translation.chapters,
      review: review,
      allowed: current,
      changes: changes,
      token: token,
      readFinding: (finding) =>
          translation.readTerminologyFinding(plan, task, finding, token),
    );
  }

  Future<BookTranslationTask?> _completedTask(
    BuildContext dialog,
    BookTranslationLanguages languages,
    CancellationToken token,
  ) async {
    final found = await whole!.completedTasks(
      plan,
      languages.target,
      token,
      taskId: _matching(languages)?.id,
      sourceLanguage: languages.source,
    );
    if (found.isEmpty) {
      throw const FormatException('当前语言还没有已完成章节');
    }
    if (found.length == 1) return found.single;
    token.check();
    if (!dialog.mounted || !current()) return null;
    return selectBookTranslationTask(
      dialog,
      tasks: found,
      chapters: whole!.chapters,
      providers: {found.first.providerId: plan.binding!.service!.label},
      allowed: () => current() && !token.isCancelled,
      changes: changes,
    );
  }

  Future<void> _changeLimits(
    BuildContext context,
    BookAssistantBudget limits,
  ) async {
    scope.check(plan);
    await runSensitive(
      context,
      scope.policy.supervision,
      SensitiveOperation.settings,
      () => scope.setLimits(plan, limits, scope.reader),
    );
  }
}

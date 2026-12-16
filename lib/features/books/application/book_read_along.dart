import '../../../core/network/cancellation_token.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../domain/book.dart';
import '../domain/book_continuity_patch.dart';
import '../domain/book_story_entry.dart';
import '../domain/book_text_version.dart';
import 'book_chapter_variants.dart';
import 'book_model_authorization.dart';
import 'book_reading_assistant.dart';
import 'book_work_reading.dart';
import 'book_work_trial_context.dart';

typedef BookReadAlongResult = ({bool matched, BookContinuityPatch? patch});

/// Consent lives only in the open reader. A different branch, provider or
/// permission revision needs a new confirmation.
final class BookReadAlong {
  BookReadAlong({
    required this.branch,
    required this.plan,
    this.keyword = '',
    this.goal = '',
  });

  final String branch, keyword, goal;
  final BookModelPreflight plan;
  static const passageLength = 1200;

  Future<BookReadAlongResult> inspect({
    required BookWorkReading reading,
    required BookChapter chapter,
    required CancellationToken token,
    required void Function(String) check,
    required Future<bool> Function() canDispatch,
  }) async {
    const skipped = (matched: false, patch: null);
    final live = reading.live;
    final through = reading.chapterNumber(chapter);
    final books = reading.books;
    final book = reading.book;
    final assistant = books.configuredAssistant;
    if (live == null ||
        live.branch != branch ||
        !reading.canEditStory ||
        !reading.canOpen(chapter) ||
        through < 2 ||
        reading.hasAdopted(chapter) ||
        book.sourceId == 'local' ||
        assistant == null ||
        books.modelBindings == null ||
        books.modelSharingPolicy == null ||
        plan.scene != ModelScene.rewrite) {
      return skipped;
    }

    void require(String value) {
      token.check();
      check(value);
      if (!reading.allowed ||
          books.store.vault.isPrivate(book.id) ||
          !books.policy.textAllowed(value)) {
        throw const ContentBlocked();
      }
      books.chapterPolicy.checkPrepared(book, chapter, value);
    }

    final variants = BookChapterVariants(books, book, chapter);
    Future<void> checkHead() async {
      require(chapter.title);
      if (await variants.editableWorkBranch(branch, live.revision, token) ==
          null) {
        throw const FormatException('分支已经更新，请重新打开');
      }
    }

    await checkHead();
    final body = (await reading.read(chapter, token)).body;
    require(body);
    require(keyword);
    require(goal);
    final story = await reading.storyIndex(1, through, token);
    final prior = reading.adoptedChaptersBefore(through).take(3).toList();
    if (prior.isEmpty && story.notes.isEmpty) return skipped;
    final changes = await reading.adoptedChanges(prior, through, token);
    final material = _match(story, changes, body, through);
    if (material == null) return skipped;
    final (:context, :start, :end) = material;
    if (context.uncheckedLocked > 0 || context.overBudget > 0) {
      throw const FormatException('请先在本章衔接里核对相关设定');
    }
    require(context.json);
    final source = workDraftChapter(book.id, chapter.id, reading.scope, body);
    final passage = source.anchor(chapter.id, start, end);
    final authorization = BookModelAuthorization(
      defaults: books.modelBindings!,
      policy: books.modelSharingPolicy!(),
      store: books.store,
      book: book,
      selection: passage,
      checkScope: () => require(passage.quote),
      validateSource: () async {
        await checkHead();
        final current = await reading.read(chapter, token);
        if (current.body != body) throw const FormatException('原章内容已变化');
        return passage;
      },
    );
    BookContinuityPatch? validate(String reply) {
      final patch = BookContinuityPatch.decode(reply, source, passage);
      if (patch != null) {
        require(patch.reason);
        require(patch.replacement);
        require(
          body.replaceRange(
            patch.anchor.start,
            patch.anchor.end,
            patch.replacement,
          ),
        );
      }
      return patch;
    }

    final selection = assistant.open(
      authorization,
      plan,
      require,
      storyContext: context,
      rewritePrompt: (revision: null),
      validateRewrite: validate,
    );
    final request = await selection.preview(
      [
        BookContinuityPatch.instruction,
        if (goal.isNotEmpty) '读者希望保留的走向：$goal',
      ].join('\n'),
      token,
    );
    if (request.state == BookConfiguredRequestState.pending) {
      throw const FormatException('上次请求未完成，可手动试写本章');
    }
    if (!request.withinBudget) throw const FormatException('今日模型用量不足');
    final reply = await selection.execute(
      request,
      token,
      canDispatch: canDispatch,
    );
    await selection.revalidate();
    return (matched: true, patch: validate(reply.result.text));
  }

  ({BookWorkTrialContext context, int start, int end})? _match(
    BookWorkStoryIndex story,
    List<BookWorkAdoptedChange> changes,
    String body,
    int through,
  ) {
    final keywordAt = keyword.isEmpty ? -1 : body.indexOf(keyword);
    var hit = keywordAt;
    // Prefer an explicit reader hint or a repeated old event over a name.
    for (final change in changes.reversed) {
      if (hit >= 0) break;
      hit = findChangedWording(body, change.before, change.after);
    }
    final facts = <String, BookWorkStoryNote>{};
    final searchNames = hit < 0;
    for (final note in story.notes) {
      final entry = note.entry;
      if (entry.kind != BookStoryEntryKind.fact) continue;
      facts[entry.id] = note;
      if (!searchNames || !entry.activeAt(through) || !note.review.checked) {
        continue;
      }
      for (final name in [entry.subject, ...entry.aliases]) {
        if (name.trim().isEmpty) continue;
        final offset = body.indexOf(name);
        if (offset >= 0 && (hit < 0 || offset < hit)) hit = offset;
      }
    }
    if (hit < 0) return null;
    var start = (hit - 360).clamp(0, body.length);
    var end = (start + passageLength).clamp(start, body.length);
    if (!versionTextBoundary(body, start)) start++;
    if (!versionTextBoundary(body, end)) end--;
    final passage = body.substring(start, end);
    // Keep unrelated facts from other scenes and stage summaries on device.
    final relevant = <String>{};
    for (final note in facts.values) {
      final entry = note.entry;
      if (!entry.activeAt(through) ||
          ![
            entry.subject,
            ...entry.aliases,
          ].any((name) => name.trim().isNotEmpty && passage.contains(name))) {
        continue;
      }
      if (note.review.checked) {
        relevant.add(entry.id);
      } else if (entry.locked ||
          note.review.conflicting ||
          note.review.identityNeedsReview ||
          note.review.dependencyNeedsReview) {
        throw const FormatException('相关设定待核对，请先查看本章衔接');
      }
    }
    final earlier = <BookWorkAdoptedChange>[];
    for (final change in changes.reversed) {
      if (findChangedWording(passage, change.before, change.after) < 0) {
        continue;
      }
      earlier.add(change);
      if (earlier.length == 2) break;
    }
    if (earlier.isEmpty && changes.isNotEmpty && keywordAt >= 0) {
      earlier.add(changes.last);
    }
    if (relevant.isEmpty && earlier.isEmpty) return null;
    final queue = relevant.toList();
    for (var i = 0; i < queue.length; i++) {
      final note = facts[queue[i]];
      if (note == null || !note.review.checked) {
        throw const FormatException('请先在本章衔接里核对相关设定的依据');
      }
      for (final id in note.entry.dependencies.keys) {
        if (relevant.add(id)) queue.add(id);
      }
    }
    final notes = [for (final id in relevant) facts[id]!];
    final context = BookWorkTrialContext.select(
      (notes: notes, withoutNotes: 0),
      first: 1,
      through: through,
      chapterIds: {for (final note in notes) note.chapter.id},
      adoptedChanges: [
        for (final change in earlier.reversed)
          (
            number: change.number,
            title: change.title,
            revision: change.revision,
            before: change.before,
            after: change.after,
            stageSummary: null,
          ),
      ],
      firstTargetChapter: through,
    );
    return (context: context, start: start, end: end);
  }
}

import 'dart:convert';
import 'dart:math';

import '../../../core/persistence/app_database.dart' show isSqliteDiskFull;
import '../../../core/persistence/metadata_domain.dart';
import '../data/book_store.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_text_version.dart';
import 'book_chapter_variants.dart';
import 'book_model_authorization.dart';
import 'book_work_stage.dart';

part 'book_work_stage_task_records.dart';

typedef BookWorkStageDestination = ({String branch, String revision});

/// Only the frozen recipe and progress are recorded here. The verified
/// chapter replies remain in the book's existing assistant result store.
final class BookWorkStageTask {
  BookWorkStageTask._({
    required this.id,
    required this.planId,
    required this.branchId,
    required this.head,
    required this.outlineId,
    required this.outlineChapter,
    required this.provider,
    required this.template,
    required this.redoFrom,
    required this.scope,
    required this.usedCalls,
    required this.usedCharacters,
    required this.completed,
    required this.adopted,
    required this.updated,
    this.browseThrough,
  });

  final String id, planId, branchId, head, outlineId, outlineChapter, provider;
  final String? template;
  final String? redoFrom;
  final BookWorkStageScope scope;
  final int usedCalls, usedCharacters, updated;
  final Set<int> completed;
  final BookWorkStageDestination? adopted;
  final int? browseThrough;

  static final _digest = RegExp(r'^[0-9a-f]{64}$');
  static const _invalid = FormatException('阶段写作任务记录无效');

  Map<String, Object?> _encode() => {
    'version': 1,
    'id': id,
    'plan': planId,
    'branch': branchId,
    'head': head,
    'outline': outlineId,
    'outlineChapter': outlineChapter,
    'provider': provider,
    'template': template,
    if (redoFrom != null) 'redoFrom': redoFrom,
    'scope': scope.toJson(),
    'usage': [usedCalls, usedCharacters],
    'completed': completed.toList()..sort(),
    if (adopted case final item?) 'adopted': [item.branch, item.revision],
    'updated': updated,
    'browseThrough': ?browseThrough,
  };

  static BookWorkStageTask _decode(Object? raw) {
    if (raw
        case {
          'version': 1,
          'id': final String id,
          'plan': final String plan,
          'branch': final String branch,
          'head': final String head,
          'outline': final String outline,
          'outlineChapter': final String chapter,
          'provider': final String provider,
          'template': final Object? template,
          'scope': final Map scopeData,
          'usage': [final int calls, final int characters],
          'completed': final List completed,
          'updated': final int updated,
        }
        when [
              id,
              plan,
              branch,
              head,
              outline,
              provider,
            ].every(_digest.hasMatch) &&
            chapter.isNotEmpty &&
            chapter.length <= 100 &&
            (template == null ||
                template is String && _digest.hasMatch(template)) &&
            completed.every((item) => item is int) &&
            calls >= 0 &&
            characters >= 0 &&
            updated >= 0) {
      final scope = BookWorkStageScope.fromJson(scopeData);
      final done = completed.cast<int>().toSet();
      if (done.length != completed.length ||
          done.any(
            (item) =>
                !scope.contains(item) ||
                !scope.predecessors(item).every(done.contains),
          ) ||
          calls > scope.budget.requests ||
          characters > scope.budget.characters) {
        throw _invalid;
      }
      final record = raw as Map;
      final redoFrom = switch (record['redoFrom']) {
        null => null,
        final String source when source != id && _digest.hasMatch(source) =>
          source,
        _ => throw _invalid,
      };
      final adopted = switch (record['adopted']) {
        null => null,
        [final String branch, final String revision]
            when done.isNotEmpty &&
                _digest.hasMatch(branch) &&
                _digest.hasMatch(revision) =>
          (branch: branch, revision: revision),
        _ => throw _invalid,
      };
      return BookWorkStageTask._(
        id: id,
        planId: plan,
        branchId: branch,
        head: head,
        outlineId: outline,
        outlineChapter: chapter,
        provider: provider,
        template: template as String?,
        redoFrom: redoFrom,
        scope: scope,
        usedCalls: calls,
        usedCharacters: characters,
        completed: Set.unmodifiable(done),
        adopted: adopted,
        updated: updated,
        browseThrough: switch (record['browseThrough']) {
          null => null,
          final int through
              when through >= 1 && through <= bookChapterCatalogLimit =>
            through,
          _ => throw _invalid,
        },
      );
    }
    throw _invalid;
  }

  BookWorkStageTask _progress({
    int? calls,
    int? characters,
    Set<int>? completed,
    BookWorkStageDestination? adopted,
    BookAssistantBudget? budget,
    int? browseThrough,
  }) => BookWorkStageTask._(
    id: id,
    planId: planId,
    branchId: branchId,
    head: head,
    outlineId: outlineId,
    outlineChapter: outlineChapter,
    provider: provider,
    template: template,
    redoFrom: redoFrom,
    scope: budget == null ? scope : scope.withBudget(budget),
    usedCalls: calls ?? usedCalls,
    usedCharacters: characters ?? usedCharacters,
    completed: completed == null ? this.completed : Set.unmodifiable(completed),
    adopted: adopted ?? this.adopted,
    updated: DateTime.now().millisecondsSinceEpoch,
    browseThrough: browseThrough ?? this.browseThrough,
  );
}

final class BookWorkStageTasks {
  const BookWorkStageTasks(this.store);

  final BookStore store;
  static const _prefix = 'books_assistant:';
  static const _suffix = ':work-stage-tasks';
  static String storageKey(Book book, {String? taskId}) => taskId == null
      ? '$_prefix${book.id}$_suffix'
      : '${_recordPrefix(book)}${versionTextDigest(taskId)}';

  static String _recordPrefix(Book book) => '${storageKey(book)}:record:';

  Future<Set<String>> publicBookIds() =>
      store.publicBookIdsWithMetadata(_prefix, suffix: _suffix);

  Future<List<BookWorkStageTask>> list(Book book, void Function() check) =>
      _listTasks(book, check);

  Future<List<BookWorkStageTask>> resumable(
    Book book,
    BookWorkStageDestination edition,
    void Function() check,
  ) => _listTasks(book, check, edition: edition);

  Future<BookWorkStageTask?> adoptedAt(
    Book book,
    String revision,
    void Function() check,
  ) async =>
      (await _listTasks(book, check, adoptedRevision: revision)).firstOrNull;

  Future<BookWorkStageTask> read(
    Book book,
    String id,
    void Function() check,
  ) async {
    check();
    await store.vault.ensureLoaded();
    return store.db.transaction(() async {
      final task = await _readRecord(book, id, check);
      return task ?? _requireTask(await _readLegacy(book, check), id);
    });
  }

  Future<BookWorkStageTask> begin(
    BookWorkStagePlan plan,
    BookModelPreflight binding,
    void Function() check, {
    String? redoFrom,
    int? browseThrough,
  }) => _atomic(
    () {
      check();
      plan.checkInstructions();
    },
    () async {
      final book = plan.reading.book;
      if (browseThrough case final through?
          when through < 1 || through > plan.reading.chapters.length) {
        throw const FormatException('查阅范围超出当前分支目录');
      }
      final signature = binding.binding?.choice.signature;
      if (signature == null || !BookWorkStageTask._digest.hasMatch(signature)) {
        throw const FormatException('请选择可用的创意改写配置');
      }
      await _ensureRecords(book, check);
      if (redoFrom != null) {
        final source = await _readRecord(book, redoFrom, check);
        if (source == null ||
            source.branchId != plan.branch.id ||
            source.head == plan.head ||
            source.provider != signature) {
          throw const FormatException('原阶段任务已变化，请重新核对');
        }
      }
      final items = await _indexedTasks(
        book,
        check,
        edition: (branch: plan.branch.id, revision: plan.head),
      );
      final budget = plan.scope.budget;
      final current = items
          .where(
            (item) =>
                item.planId == plan.id &&
                item.provider == signature &&
                item.redoFrom == redoFrom &&
                (redoFrom != null ||
                    item.scope.budget.requests == budget.requests &&
                        item.scope.budget.characters == budget.characters),
          )
          .firstOrNull;
      if (current != null) {
        if (browseThrough != null &&
            browseThrough > (current.browseThrough ?? 0)) {
          final updated = current._progress(browseThrough: browseThrough);
          await _saveRecord(book, updated);
          return updated;
        }
        return current;
      }
      final random = Random.secure();
      final job = BookWorkStageTask._(
        id: versionTextDigest(
          jsonEncode(List.generate(32, (_) => random.nextInt(256))),
        ),
        planId: plan.id,
        branchId: plan.branch.id,
        head: plan.head,
        outlineId: plan.outline.entry.id,
        outlineChapter: plan.outline.chapter.id,
        provider: signature,
        template: plan.template?.id,
        redoFrom: redoFrom,
        scope: plan.scope,
        usedCalls: 0,
        usedCharacters: 0,
        completed: const {},
        adopted: null,
        updated: DateTime.now().millisecondsSinceEpoch,
        browseThrough: browseThrough,
      );
      await _saveRecord(book, job);
      return job;
    },
  );

  Future<BookWorkStageTask> reserve(
    Book book,
    String id,
    int chapter,
    int characters,
    void Function() check,
  ) => _update(book, id, check, (task) {
    _checkAvailable(task, chapter);
    final calls = task.usedCalls + 1;
    final total = task.usedCharacters + characters;
    if (characters < 1 ||
        calls > task.scope.budget.requests ||
        total > task.scope.budget.characters) {
      throw const FormatException('阶段任务的已确认用量上限不足');
    }
    return task._progress(calls: calls, characters: total);
  });

  Future<BookWorkStageTask> complete(
    Book book,
    String id,
    int chapter,
    void Function() check,
  ) => _update(book, id, check, (task) {
    if (task.completed.contains(chapter) && task.adopted == null) return task;
    _checkAvailable(task, chapter);
    return task._progress(completed: {...task.completed, chapter});
  });

  Future<BookWorkStageTask> adopt(
    Book book,
    String id,
    BookWorkBranch branch,
    void Function() check,
  ) => _update(book, id, check, (task) {
    if (task.adopted != null || task.completed.isEmpty) {
      throw const FormatException('此阶段任务已采用或没有已保存稿件');
    }
    return task._progress(adopted: (branch: branch.id, revision: branch.head!));
  });

  Future<BookWorkStageTask> adjustBudget(
    Book book,
    String id,
    BookAssistantBudget budget,
    BookAssistantBudget limits,
    void Function() check,
  ) => _update(book, id, check, (task) {
    if (task.adopted != null ||
        budget.requests < max(1, task.usedCalls) ||
        budget.characters < max(1, task.usedCharacters) ||
        budget.requests > limits.requests ||
        budget.characters > limits.characters) {
      throw const FormatException('请保留已使用额度，并将新上限设在模型许可范围内');
    }
    return task._progress(budget: budget);
  });

  void _checkAvailable(BookWorkStageTask task, int chapter) {
    if (task.adopted != null ||
        !task.scope.contains(chapter) ||
        task.completed.contains(chapter) ||
        !task.scope.predecessors(chapter).every(task.completed.contains)) {
      throw const FormatException('此章或其依赖的任务状态已变化');
    }
  }

  Future<BookWorkStageTask> _update(
    Book book,
    String id,
    void Function() check,
    BookWorkStageTask Function(BookWorkStageTask) change,
  ) => _atomic(check, () async {
    final saved = await _readRecord(book, id, check);
    final legacy = saved == null ? await _readLegacy(book, check) : null;
    final current = saved ?? _requireTask(legacy!, id);
    final next = change(current);
    if (!identical(current, next)) {
      if (legacy != null) await _writeRecordIndex(book, legacy, check);
      await _saveRecord(book, next);
    }
    return next;
  });

  Future<T> _atomic<T>(void Function() check, Future<T> Function() run) async {
    check();
    await store.vault.ensureLoaded();
    try {
      return await store.db.atomic(
        () async {
          check();
          store.db.beforeCommit(check);
          return run();
        },
        tables: {'app_meta'},
        metadataDomains: {MetadataDomain.books},
      );
    } catch (error) {
      if (isSqliteDiskFull(error)) {
        throw const FormatException('磁盘空间不足，请腾出空间后重试阶段任务');
      }
      rethrow;
    }
  }
}

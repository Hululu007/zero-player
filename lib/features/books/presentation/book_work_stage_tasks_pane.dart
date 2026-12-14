import 'package:flutter/material.dart';

import '../../../app/app_services.dart';
import '../../../core/network/cancellation_token.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../application/book_chapter_variants.dart';
import '../application/book_work_stage.dart';
import '../application/book_work_stage_run.dart';
import '../application/book_work_stage_task_open.dart';
import '../application/book_work_stage_tasks.dart';
import '../domain/book.dart';
import 'book_chapter_version_dialog.dart';
import 'book_configured_translation_flow.dart';
import 'book_work_stage_flow.dart';

typedef _StageTaskRow = ({
  Book book,
  BookChapter chapter,
  BookWorkStageTask task,
});

final class BookWorkStageTasksPane extends StatefulWidget {
  const BookWorkStageTasksPane({super.key, required this.services});

  final AppServices services;

  @override
  State<BookWorkStageTasksPane> createState() => _BookStageTasksPaneState();
}

final class _BookStageTasksPaneState extends State<BookWorkStageTasksPane>
    with WidgetsBindingObserver {
  late final _books = widget.services.books;
  late final _tasks = BookWorkStageTasks(_books.store);
  late final _changes = Listenable.merge([
    _books.policy,
    _books.moduleChanges,
    _books.sourceRiskChanges,
    _books.readingCleanup,
    _books.store.vault,
  ]);
  late Future<List<_StageTaskRow>> _items;
  CancellationToken? _loading, _opening;
  late bool _foreground = _isForeground(WidgetsBinding.instance.lifecycleState);

  static bool _isForeground(AppLifecycleState? state) =>
      state == null || state == AppLifecycleState.resumed;

  bool get _enabled =>
      !_books.closing &&
      widget.services.bookModuleEnabled(BookKind.text) &&
      _books.kindAllowed(BookKind.text) &&
      _books.configuredAssistant != null &&
      _books.modelBindings != null &&
      _books.modelSharingPolicy != null;

  bool _allowed(Book book) =>
      _enabled &&
      book.kind == BookKind.text &&
      book.sourceId != 'local' &&
      !_books.store.vault.isPrivate(book.id) &&
      _books.bookAllowed(book);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _changes.addListener(_refresh);
    _items = _load();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = _isForeground(state);
    if (!_foreground) _opening?.cancel();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _changes.removeListener(_refresh);
    _loading?.cancel();
    _opening?.cancel();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    final items = _load();
    setState(() {
      _items = items;
    });
  }

  Future<List<_StageTaskRow>> _load() async {
    _loading?.cancel();
    if (!_enabled) return const [];
    final token = _loading = CancellationToken();
    try {
      return await _books.runChapterModelWork(token, _readTasks);
    } on RequestCancelled {
      return const [];
    } finally {
      if (identical(_loading, token)) _loading = null;
    }
  }

  Future<List<_StageTaskRow>> _readTasks(CancellationToken token) async {
    await _books.ensureSourceRiskLoaded();
    await _books.store.vault.ensureLoaded();
    token.check();
    final ids = await _tasks.publicBookIds();
    token.check();
    if (ids.isEmpty) return const [];
    final entries = [
      ...await _books.store.shelf(),
      ...await _books.store.detachedShelf(),
    ];
    final rows = <_StageTaskRow>[];
    for (final entry in entries) {
      token.check();
      final book = entry.book;
      if (!ids.remove(book.id) || !_allowed(book)) continue;
      final chapter = entry.chapters
          .where((item) => _books.policy.textAllowed(item.title))
          .firstOrNull;
      if (chapter == null) continue;
      final jobs = await _tasks.list(book, () {
        token.check();
        if (!_allowed(book)) throw const RequestCancelled();
      });
      rows.addAll([
        for (final task in jobs) (book: book, chapter: chapter, task: task),
      ]);
    }
    return rows
      ..sort((left, right) => right.task.updated.compareTo(left.task.updated));
  }

  Future<void> _open(_StageTaskRow row) async {
    if (!_foreground || _opening != null || !_allowed(row.book)) return;
    final token = _opening = CancellationToken();
    final cancelled = ValueNotifier(false);
    final detach = token.listen(() => cancelled.value = true);
    setState(() {});
    try {
      await _openScoped(row, token, cancelled);
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      _notice(row.book, error.message);
    } on Exception {
      _notice(row.book, '暂时无法打开阶段写作任务');
    } finally {
      detach();
      cancelled.dispose();
      if (identical(_opening, token)) _opening = null;
      _refresh();
    }
  }

  void _notice(Book book, String message) {
    if (!mounted || !_foreground || !_allowed(book)) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openScoped(
    _StageTaskRow row,
    CancellationToken token,
    Listenable cancelled,
  ) async {
    await _books.chapterPolicy.load();
    await _books.readingCleanup.load();
    final display = _books.chapterPolicy.displayRevision;
    final cleanup = _books.readingCleanup.revision;
    final lease = _books.downloadGuard.lease();
    final route = mounted ? ModalRoute.of(context) : null;
    bool allowed() =>
        mounted &&
        route?.isActive != false &&
        _foreground &&
        !token.isCancelled &&
        _allowed(row.book) &&
        _books.chapterPolicy.displayRevision == display &&
        _books.readingCleanup.revision == cleanup &&
        _books.downloadGuard.lease() == lease;
    void check(String text) {
      if (!allowed()) throw const RequestCancelled();
      if (!_books.policy.textAllowed(text)) throw const ContentBlocked();
    }

    final changes = Listenable.merge([
      _changes,
      _books.modelSharingPolicy!(),
      cancelled,
    ]);
    Future<bool> canDispatch() =>
        canDispatchBookModelWork(widget.services.platform, allowed);
    final task = await _tasks.read(
      row.book,
      row.task.id,
      () => check(row.book.title),
    );
    final versions = BookChapterVariants(
      _books,
      row.book,
      row.chapter,
      stillAllowed: allowed,
    );
    Future<BookWorkStagePlan> prepare({bool current = false}) =>
        _books.runChapterModelWork(token, (active) async {
          final detach = active.listen(token.cancel);
          try {
            return await openBookWorkStageTask(
              versions,
              task,
              limits: _books.configuredAssistant!.budget,
              check: check,
              token: token,
              current: current,
            );
          } finally {
            detach();
          }
        });

    final plan = await prepare();
    if (!mounted || !allowed()) return;
    BookWorkStageRun? rebuild;
    await showPreparedBookWorkStage(
      context,
      plan,
      lifetime: token,
      changes: changes,
      allowed: allowed,
      canDispatch: canDispatch,
      task: task,
      reprepare: plan.branch.state == BookWorkBranchState.active
          ? (run) => rebuild = run
          : null,
    );
    final original = rebuild;
    if (original == null || !mounted || !allowed()) return;
    final next = await prepare(current: true);
    final review = await _books.runChapterModelWork(
      token,
      (active) => BookWorkStageRedo.prepare(original, next, active),
    );
    if (!mounted || !allowed()) return;
    final confirmed = await showBookWorkStageRedo(
      context,
      review,
      changes: changes,
      allowed: allowed,
    );
    if (!confirmed || !mounted || !allowed()) return;
    final run = await _books.runChapterModelWork(token, review.start);
    if (!mounted || !allowed()) return;
    await showBookWorkStageRun(
      context,
      run: run,
      lifetime: token,
      changes: changes,
      canDispatch: canDispatch,
    );
  }

  Widget _tile(_StageTaskRow row) {
    final task = row.task;
    final status = task.adopted != null
        ? '已采用'
        : '${task.completed.length}/${task.scope.chapterCount} 章已保存';
    final label = task.scope.repairOf != null || task.redoFrom != null
        ? '阶段重做'
        : '阶段写作';
    return ListTile(
      title: Text(row.book.title),
      subtitle: Text('$label · ${task.scope.chapterLabel} · $status'),
      trailing: const Icon(Icons.chevron_right),
      onTap: _opening == null ? () => _open(row) : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled) return const Center(child: Text('阶段写作暂不可用'));
    return FutureBuilder(
      future: _items,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) return const Center(child: Text('读取阶段写作任务失败'));
        final entries =
            snapshot.data?.where((item) => _allowed(item.book)).toList() ??
            const <_StageTaskRow>[];
        if (entries.isEmpty) return const Center(child: Text('书架中还没有阶段写作任务'));
        return ListView.separated(
          itemCount: entries.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (context, index) => _tile(entries[index]),
        );
      },
    );
  }
}

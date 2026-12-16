import 'dart:async';

import 'package:flutter/material.dart';
import '../../settings/presentation/book_parallelism_dialog.dart';

import '../../../app/app_services.dart';
import '../data/book_download_coordinator.dart';
import '../data/book_download_source_health.dart';
import '../data/book_store.dart';
import '../domain/book.dart';
import '../domain/book_download_plan.dart';
import 'book_batch_actions.dart';
import 'book_detail_page.dart';
import 'book_download_progress.dart';
import 'book_library_whole_translation.dart';
import 'book_vault_dialogs.dart';
import 'book_page_route.dart';
import 'book_text_policy_dialog.dart';
import 'book_blocked_chapters_dialog.dart';
import '../data/book_chapter_policy.dart';
import '../../../core/network/cancellation_token.dart';

part 'book_download_batch.dart';

typedef _DownloadItem = ({
  BookShelfEntry entry,
  bool shelfCatalog,
  BookDownloadPlan? plan,
  Set<String> saved,
  Map<String, String> blocked,
  Map<String, String> failed,
});

enum _DownloadFilter { all, running, pending, saved }

final class BookDownloadManagementPage extends StatefulWidget {
  const BookDownloadManagementPage({
    super.key,
    required this.services,
    this.private = false,
    this.inline = false,
    this.initialKind,
  });
  final AppServices services;
  final bool private, inline;
  final BookKind? initialKind;

  @override
  State<BookDownloadManagementPage> createState() =>
      _BookDownloadManagementPageState();
}

final class _BookDownloadManagementPageState
    extends State<BookDownloadManagementPage> {
  List<_DownloadItem> _items = [];
  final _active = <String, BookDownloadTask>{};
  final _taskChanges = ValueNotifier<int>(0);
  final _settling = <String>{};
  final _interruptions = <String, String>{};
  final Set<String> _busyIds = {};
  final _selection = <String>{};
  bool _selecting = false, _batchBusy = false;
  void _changeSelection(VoidCallback change) => setState(change);
  late BookKind? _kind = widget.initialKind;
  _DownloadFilter _filter = _DownloadFilter.all;
  int _sequence = 0;
  Future<void>? _refreshing;
  bool _loading = true;
  String? _error;

  BookDownloadCoordinator get _manager => widget.services.bookDownloads;

  @override
  void initState() {
    super.initState();
    _manager.addListener(_tasksChanged);
    for (final task in _manager.activeTasks) {
      _active[task.book.id] = task;
    }
    widget.services.books.store.vault.addListener(_vaultChanged);
    widget.services.contentPolicy.addListener(_policyChanged);
    widget.services.books.sourceRiskChanges.addListener(_policyChanged);
    unawaited(_reload());
  }

  @override
  void dispose() {
    _manager.removeListener(_tasksChanged);
    _taskChanges.dispose();
    widget.services.books.store.vault.removeListener(_vaultChanged);
    widget.services.contentPolicy.removeListener(_policyChanged);
    widget.services.books.sourceRiskChanges.removeListener(_policyChanged);
    super.dispose();
  }

  void _vaultChanged() {
    if (!mounted) return;
    _sequence++;
    setState(() {
      _items = [];
      _selection.clear();
      _interruptions.clear();
    });
    unawaited(_reload());
  }

  void _policyChanged() {
    if (!mounted) return;
    setState(() {
      if (_kind case final kind?
          when !widget.services.bookModuleEnabled(kind)) {
        _kind = null;
      }
      _items.removeWhere(
        (item) => !widget.services.books.bookAllowed(item.entry.book),
      );
    });
    unawaited(_reload());
  }

  void _tasksChanged() {
    if (!mounted) return;
    final running = _manager.activeTasks;
    if (_active.length == running.length &&
        running.every((task) => identical(_active[task.book.id], task))) {
      return;
    }

    // Chapter and byte progress are observed by their own rows. Only a
    // membership change can affect the filters and the stored plan summaries.
    final next = {for (final task in running) task.book.id: task};
    var reload = false;
    for (final task in _active.values) {
      final id = task.book.id;
      if (identical(task, next[id]) || !_bookVisible(task.book)) continue;
      _settling.add(id);
      reload = true;
      if ((task.status == BookDownloadStatus.paused ||
              task.status == BookDownloadStatus.failed) &&
          task.error != null) {
        _interruptions[id] = task.error!;
      }
    }
    for (final task in running) {
      final id = task.book.id;
      if (identical(_active[id], task)) continue;
      _interruptions.remove(id);
      _settling.remove(id);
      if (_bookVisible(task.book) &&
          !_items.any((item) => item.entry.book.id == id)) {
        reload = true;
      }
    }
    _active
      ..clear()
      ..addAll(next);
    _taskChanges.value++;
    if (reload) {
      unawaited(_reload());
    } else {
      setState(() {});
    }
  }

  Future<Set<String>> _saved(Book book) => switch (book.kind) {
    BookKind.text => widget.services.books.store.savedText(book),
    BookKind.comic => widget.services.books.store.savedImages(book),
    BookKind.audio => widget.services.books.savedAudio(book),
  };

  Future<void> _reload() {
    _sequence++;
    return _refreshing ??= _drainReloads().whenComplete(
      () => _refreshing = null,
    );
  }

  Future<void> _drainReloads() async {
    while (mounted) {
      final sequence = _sequence;
      await _readItems(sequence);
      if (_sequence == sequence) break;
    }
  }

  Future<void> _readItems(int sequence) async {
    if (mounted) setState(() => _loading = true);
    try {
      await widget.services.books.ensureSourceRiskLoaded();
      final store = widget.services.books.store;
      final plans = widget.private
          ? await store.vaultDownloadPlans()
          : await store.downloadPlans();
      final shelf = widget.private
          ? await store.vaultShelf()
          : await store.shelf();
      final detached = await store.detachedShelf(private: widget.private);
      final shelfIds = {for (final entry in shelf) entry.book.id};
      final items = <_DownloadItem>[];
      final seen = <String>{};
      for (final entry in [...shelf, ...detached]) {
        if (!mounted || sequence != _sequence) return;
        final book = entry.book;
        if (!widget.services.books.bookAllowed(book) || !seen.add(book.id)) {
          continue;
        }
        final plan = plans[book.id];
        final active = _manager.active(book);
        final saved = await _saved(book);
        final failed = await _failed(book);
        if (plan != null ||
            active != null ||
            saved.isNotEmpty ||
            failed.isNotEmpty) {
          items.add((
            entry: entry,
            shelfCatalog: shelfIds.contains(book.id),
            plan: plan,
            saved: saved,
            blocked: await _blocked(book),
            failed: failed,
          ));
          seen.add(book.id);
        }
      }
      for (final task in _manager.activeTasks) {
        final book = task.book;
        if (seen.contains(book.id) ||
            store.vault.isPrivate(book.id) != widget.private ||
            (widget.private && !store.vault.unlocked) ||
            !widget.services.books.bookAllowed(book)) {
          continue;
        }
        items.add((
          entry: BookShelfEntry(book, task.chapters, null, 0, false, 0),
          shelfCatalog: false,
          plan: plans[book.id],
          saved: await _saved(book),
          blocked: await _blocked(book),
          failed: await _failed(book),
        ));
      }
      if (!mounted || sequence != _sequence) return;
      setState(() {
        _items = items;
        _selection.retainAll(items.map((item) => item.entry.book.id));
        _settling.clear();
        _interruptions.removeWhere(
          (id, _) => !items.any(
            (item) => item.entry.book.id == id && item.plan != null,
          ),
        );
        _loading = false;
        _error = null;
      });
    } on Exception {
      if (mounted && sequence == _sequence) {
        setState(() {
          _loading = false;
          _error = '无法读取下载记录';
        });
      }
    }
  }

  Future<Map<String, String>> _blocked(Book book) async {
    final raw = await widget.services.books.store.readBookValue(
      book,
      'books_download_blocked:${book.id}',
    );
    if (raw is! Map) return {};
    return {
      for (final key in raw.keys.whereType<String>())
        key: raw[key] == '监管关键词命中' ? '监管关键词命中' : '成人正文规则命中',
    };
  }

  Future<Map<String, String>> _failed(Book book) async {
    final raw = await widget.services.books.store.readBookValue(
      book,
      'books_download_failures:${book.id}',
    );
    return {
      if (raw is Map)
        for (final key in raw.keys.whereType<String>())
          key: bookDownloadFailureReason(raw[key]),
    };
  }

  Future<void> _failureReport(_DownloadItem item) async {
    final chapters = [
      for (final (position, chapter) in item.entry.chapters.indexed)
        if (item.failed[chapter.id] case final reason?)
          (position, chapter, reason),
    ];
    final book = item.entry.book;
    final books = widget.services.books;
    final vault = books.store.vault;
    bool allowed(BookChapter chapter) =>
        books.policy.textAllowed(chapter.title);
    final selected = {
      for (final (_, chapter, _) in chapters)
        if (allowed(chapter)) chapter.id,
    };
    final changes = Listenable.merge([
      books.policy,
      books.sourceRiskChanges,
      vault,
      _taskChanges,
    ]);
    final retry = await showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => ListenableBuilder(
          listenable: changes,
          builder: (context, _) {
            final visible = _bookVisible(book);
            final canRetry = visible && _manager.active(book) == null;
            final eligible = visible
                ? [
                    for (final (_, chapter, _) in chapters)
                      if (allowed(chapter)) chapter.id,
                  ]
                : const <String>[];
            final checked = eligible.where(selected.contains).length;
            return AlertDialog(
              title: const Text('仅重试所选失败章节'),
              content: visible
                  ? SizedBox(
                      width: 420,
                      height: 320,
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '已选 $checked / ${eligible.length} 章',
                                ),
                              ),
                              TextButton(
                                onPressed: eligible.isEmpty
                                    ? null
                                    : () => update(() {
                                        if (checked == eligible.length) {
                                          selected.clear();
                                        } else {
                                          selected.addAll(eligible);
                                        }
                                      }),
                                child: Text(
                                  checked == eligible.length ? '清空选择' : '全选',
                                ),
                              ),
                            ],
                          ),
                          Expanded(
                            child: _failureChapters(
                              chapters,
                              selected,
                              allowed,
                              update,
                            ),
                          ),
                        ],
                      ),
                    )
                  : const Text('作品当前不可访问'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('关闭'),
                ),
                if (canRetry && book.kind != BookKind.comic)
                  TextButton(
                    onPressed: checked > 0
                        ? () => Navigator.pop(context, 'fallback')
                        : null,
                    child: const Text('跳过原源，仅用其他书源'),
                  ),
                if (canRetry)
                  FilledButton(
                    onPressed: checked > 0
                        ? () => Navigator.pop(context, 'original')
                        : null,
                    child: const Text('用原源重试所选章节'),
                  ),
              ],
            );
          },
        ),
      ),
    );
    if (!mounted ||
        retry == null ||
        _manager.active(book) != null ||
        !_bookVisible(book)) {
      return;
    }
    final retryIds = [
      for (final (_, chapter, _) in chapters)
        if (selected.contains(chapter.id) && allowed(chapter)) chapter.id,
    ];
    if (retryIds.isEmpty) return;
    _manager.start(
      book,
      item.entry.chapters,
      BookDownloadPlan(
        1,
        item.entry.chapters.length,
        retry == 'fallback' && book.kind != BookKind.comic,
        chapterIds: retryIds,
        retryCount: item.plan?.retryCount ?? BookDownloadPlan.defaultRetryCount,
      ),
      keepPlan: false,
      otherSourcesOnly: retry == 'fallback',
    );
  }

  Widget _failureChapters(
    List<(int, BookChapter, String)> chapters,
    Set<String> selected,
    bool Function(BookChapter) allowed,
    StateSetter update,
  ) => ListView.builder(
    itemCount: chapters.length,
    itemBuilder: (_, index) {
      final (position, chapter, reason) = chapters[index];
      if (!allowed(chapter)) {
        return ListTile(title: Text('第${position + 1}章 · 内容已过滤'));
      }
      return CheckboxListTile(
        value: selected.contains(chapter.id),
        title: Text('第${position + 1}章 · ${chapter.title}'),
        subtitle: Text(reason),
        onChanged: (checked) => update(() {
          if (checked == true) {
            selected.add(chapter.id);
          } else {
            selected.remove(chapter.id);
          }
        }),
      );
    },
  );

  Future<void> _blockedReport(_DownloadItem item) => showBlockedChaptersDialog(
    context,
    chapters: [
      for (final (index, chapter) in item.entry.chapters.indexed)
        if (item.blocked[chapter.id] case final reason?)
          (
            position: index + 1,
            reason: reason,
            review: () => _reviewChapter(item.entry.book, chapter),
          ),
    ],
    replacements: () =>
        showBookTextReplacements(context, widget.services.books),
  );

  Future<void> _reviewChapter(Book book, BookChapter chapter) async {
    final books = widget.services.books;
    final token = CancellationToken();
    try {
      await books.readText(book, chapter, token);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('此章当前已可读取，可继续下载重试')));
      }
    } on ChapterContentBlocked catch (block) {
      if (mounted) await reviewBlockedChapter(context, books, block);
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('章节无法复核，请检查来源或网络')));
      }
    } finally {
      token.cancel();
    }
  }

  Future<void> _action(Book book, Future<void> Function() action) async {
    if (!_busyIds.add(book.id)) return;
    setState(() {});
    try {
      await action();
      await _reload();
    } on Exception {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('操作未完成，请检查文件或内容权限')));
      }
    } finally {
      _busyIds.remove(book.id);
      if (mounted) setState(() {});
    }
  }

  Future<bool> _confirm(String title, String body) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('确认'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _removePlan(Book book) async {
    if (!await _confirm('移除下载计划？', '已保存的章节仍会保留，可从书籍详情重新选择下载。')) return;
    await _action(book, () => _manager.removePlan(book));
  }

  Future<void> _deleteOffline(Book book) async {
    if (!await _confirm('删除离线内容？', '将删除这本书已下载的章节，保留书架记录和阅读进度。')) return;
    await _action(book, () => _clearDownload(book));
  }

  Future<void> _clearDownload(Book book) async {
    await _manager.removePlan(book);
    if (!_bookVisible(book)) return;
    if (book.kind == BookKind.audio) {
      await widget.services.books.removeSavedAudio(book);
    } else {
      await widget.services.books.store.clearOffline(book);
    }
  }

  Future<void> _open(Book book) async {
    await Navigator.of(context).push(
      BookPageRoute<void>(
        builder: (_) =>
            BookDetailPage(services: widget.services, initial: book),
      ),
    );
    if (mounted) await _reload();
  }

  bool _bookVisible(Book book) {
    final books = widget.services.books;
    final vault = books.store.vault;
    return vault.isPrivate(book.id) == widget.private &&
        (!widget.private || vault.unlocked) &&
        books.bookAllowed(book);
  }

  bool _canTranslateWhole(_DownloadItem item) =>
      !widget.private &&
      item.shelfCatalog &&
      item.plan == null &&
      _manager.active(item.entry.book) == null &&
      item.entry.catalogOmitted == 0 &&
      canInspectDownloadedBook(widget.services.books, item.entry.book) &&
      hasDownloadedCatalog(item.entry.chapters, item.saved);

  List<_DownloadItem> get _visible => _items.where((item) {
    if (!_bookVisible(item.entry.book)) return false;
    if (_kind != null && item.entry.book.kind != _kind) return false;
    final running = _manager.active(item.entry.book) != null;
    return switch (_filter) {
      _DownloadFilter.all => true,
      _DownloadFilter.running => running,
      _DownloadFilter.pending => !running && item.plan != null,
      _DownloadFilter.saved =>
        !running && item.plan == null && item.saved.isNotEmpty,
    };
  }).toList();

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    return Scaffold(
      appBar: widget.inline
          ? null
          : AppBar(
              title: const Text('书籍下载管理'),
              actions: [
                IconButton(
                  tooltip: '刷新下载记录',
                  onPressed: _reload,
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
      body: Column(
        children: [
          _filters(),
          _batchBar(visible),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: _error != null
                ? Center(
                    child: TextButton(
                      onPressed: _reload,
                      child: Text('$_error，重试'),
                    ),
                  )
                : visible.isEmpty
                ? Center(child: Text(_loading ? '正在读取下载记录…' : '暂无符合条件的下载'))
                : RefreshIndicator(
                    onRefresh: _reload,
                    child: ListView.builder(
                      itemCount: visible.length,
                      itemBuilder: (_, index) => _tile(visible[index]),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _filters() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final kinds = DropdownButton<BookKind?>(
          value: _kind,
          isExpanded: constraints.maxWidth < 620,
          items: [
            const DropdownMenuItem(value: null, child: Text('全部类型')),
            for (final kind in BookKind.values.where(
              widget.services.bookModuleEnabled,
            ))
              DropdownMenuItem(
                value: kind,
                child: Text(switch (kind) {
                  BookKind.text => '文字',
                  BookKind.comic => '漫画',
                  BookKind.audio => '听书',
                }),
              ),
          ],
          onChanged: (value) => setState(() => _kind = value),
        );
        final states = DropdownButton<_DownloadFilter>(
          value: _filter,
          isExpanded: constraints.maxWidth < 620,
          items: const [
            DropdownMenuItem(value: _DownloadFilter.all, child: Text('全部状态')),
            DropdownMenuItem(
              value: _DownloadFilter.running,
              child: Text('下载中'),
            ),
            DropdownMenuItem(
              value: _DownloadFilter.pending,
              child: Text('待续传'),
            ),
            DropdownMenuItem(value: _DownloadFilter.saved, child: Text('已保存')),
          ],
          onChanged: (value) =>
              setState(() => _filter = value ?? _DownloadFilter.all),
        );
        final settings = IconButton(
          tooltip: '书籍下载与搜索并发',
          icon: const Icon(Icons.tune),
          onPressed: () => showBookParallelism(
            context,
            widget.services.settings,
            kind: _kind,
          ),
        );
        if (constraints.maxWidth >= 620) {
          return Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [kinds, states, settings],
          );
        }
        // On phones keep both filters on a single row so they never wrap into
        // a second line above the list.
        return Row(
          children: [
            Expanded(child: kinds),
            const SizedBox(width: 8),
            Expanded(child: states),
            settings,
          ],
        );
      },
    ),
  );

  Widget _tile(_DownloadItem item) {
    final book = item.entry.book;
    final task = _manager.active(book);
    final settling = _settling.contains(book.id);
    final busy = _busyIds.contains(book.id) || settling;
    final count = item.saved.length;
    final plan = item.plan;
    final canResume =
        task == null &&
        !settling &&
        plan != null &&
        (item.entry.chapters.isNotEmpty ||
            book.kind == BookKind.text && book.sourceId != 'local');
    final planned = task != null || plan == null
        ? const <String>{}
        : plan.chapterIds?.toSet() ??
              item.entry.chapters
                  .skip(plan.fullBook ? 0 : plan.first - 1)
                  .take(
                    plan.fullBook
                        ? item.entry.chapters.length
                        : plan.last - plan.first + 1,
                  )
                  .map((chapter) => chapter.id)
                  .toSet();
    final savedInPlan = planned.where(item.saved.contains).length;
    final missing =
        task?.missingChapterIds.length ??
        (plan?.chapterIds == null
            ? 0
            : planned.difference({
                for (final chapter in item.entry.chapters) chapter.id,
              }).length);
    final status = settling
        ? '正在更新下载记录…'
        : plan != null
        ? '待续传 · 计划 $savedInPlan/${planned.length} 章 · 全书离线 $count 章'
        : count > 0
        ? '已离线 $count 章'
        : '待重试';
    return ListTile(
      selected: _selecting && _selection.contains(book.id),
      leading: _selecting
          ? Checkbox(
              value: _selection.contains(book.id),
              onChanged: _batchBusy ? null : (_) => _toggleBook(book),
            )
          : Icon(switch (book.kind) {
              BookKind.text => Icons.menu_book_outlined,
              BookKind.comic => Icons.auto_stories_outlined,
              BookKind.audio => Icons.headphones_outlined,
            }),
      title: Text(book.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (task != null)
            BookDownloadProgress(
              task: task,
              controls: !_selecting && !busy,
              showPause: true,
            )
          else
            Text(status),
          if (_interruptions[book.id] case final reason? when canResume)
            Text(reason),
          if (canResume && !_selecting)
            Text(
              '${plan.rangeDescription} · ${plan.sourceDescription} · 每章最多重试 ${plan.retryCount} 次',
            ),
          if (canResume && !_selecting)
            TextButton.icon(
              onPressed: busy
                  ? null
                  : () => _manager.start(book, item.entry.chapters, plan),
              icon: const Icon(Icons.play_arrow, size: 18),
              label: const Text('继续计划内未完成章节'),
            ),
          if (task == null && !settling) ...[
            if (missing > 0) Text('目录缺少 $missing 个目标章节，计划已保留'),
            if (item.blocked.isNotEmpty)
              Text('过滤跳过 ${item.blocked.length} 章，可在管理菜单复核'),
            if (item.failed.isNotEmpty) Text('下载失败 ${item.failed.length} 章'),
          ],
          if (task == null && item.failed.isNotEmpty && !_selecting && !busy)
            TextButton.icon(
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('查看并重试失败章节'),
              onPressed: () => _failureReport(item),
            ),
        ],
      ),
      onTap: _batchBusy
          ? null
          : _selecting
          ? () => _toggleBook(book)
          : () => _open(book),
      trailing: _selecting
          ? null
          : PopupMenuButton<String>(
              tooltip: '管理下载',
              enabled: !busy,
              onSelected: (action) {
                if (!mounted ||
                    !_bookVisible(book) ||
                    _settling.contains(book.id) ||
                    !identical(task, _manager.active(book))) {
                  return;
                }
                switch (action) {
                  case 'failures':
                    unawaited(_failureReport(item));
                  case 'blocked':
                    unawaited(_blockedReport(item));
                  case 'pause':
                    task?.pause();
                  case 'resume' || 'resume_fallback':
                    if (item.plan case final plan?) {
                      _manager.start(
                        book,
                        item.entry.chapters,
                        plan.withFallback(action == 'resume_fallback'),
                      );
                    }
                  case 'remove':
                    unawaited(_removePlan(book));
                  case 'translate_whole':
                    if (_canTranslateWhole(item)) {
                      unawaited(
                        showLibraryWholeTranslation(
                          context,
                          books: widget.services.books,
                          book: book,
                          platform: widget.services.platform,
                        ),
                      );
                    }
                  case 'delete':
                    unawaited(_deleteOffline(book));
                }
              },
              itemBuilder: (_) => [
                if (_canTranslateWhole(item))
                  const PopupMenuItem(
                    value: 'translate_whole',
                    child: Text(translateDownloadedBookLabel),
                  ),
                if (task == null && item.failed.isNotEmpty)
                  const PopupMenuItem(
                    value: 'failures',
                    child: Text('失败章节与重试'),
                  ),
                if (task == null && item.blocked.isNotEmpty)
                  const PopupMenuItem(
                    value: 'blocked',
                    child: Text('过滤原因与章节复核'),
                  ),
                if (task != null)
                  const PopupMenuItem(value: 'pause', child: Text('暂停')),
                if (canResume)
                  const PopupMenuItem(value: 'resume', child: Text('仅用原源继续计划')),
                if (canResume &&
                    book.kind == BookKind.text &&
                    book.sourceId != 'local')
                  const PopupMenuItem(
                    value: 'resume_fallback',
                    child: Text('继续计划，失败后自动换源'),
                  ),
                if (item.plan != null)
                  const PopupMenuItem(value: 'remove', child: Text('移除下载计划')),
                if (count > 0)
                  const PopupMenuItem(value: 'delete', child: Text('删除离线内容')),
              ],
            ),
    );
  }
}

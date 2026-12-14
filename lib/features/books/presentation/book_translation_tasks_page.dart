import 'package:flutter/material.dart';

import '../../../app/app_services.dart';
import '../../../core/network/cancellation_token.dart';
import '../application/book_configured_chapter_translation.dart';
import '../application/book_translation_settings.dart';
import '../application/book_translation_tasks.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import 'book_library_whole_translation.dart';
import 'book_page_route.dart';
import 'book_reader_page.dart';
import 'book_vault_gate.dart';
import 'book_work_stage_tasks_pane.dart';

typedef _TaskItem = ({
  Book book,
  BookTranslationTask task,
  String? title,
  String? provider,
});

final class BookTranslationTasksPage extends StatefulWidget {
  const BookTranslationTasksPage({super.key, required this.services});

  final AppServices services;

  @override
  State<BookTranslationTasksPage> createState() => _BookTranslationTasksState();
}

final class _BookTranslationTasksState extends State<BookTranslationTasksPage> {
  late final _books = widget.services.books;
  late final _tasks = BookTranslationTasks(_books.store);
  late final _changes = Listenable.merge([
    _books.moduleChanges,
    _books.policy,
    _books.sourceRiskChanges,
    _books.store.vault,
  ]);
  late Future<List<_TaskItem>?> _items;
  CancellationToken? _loadToken;
  bool _opening = false;

  bool get _enabled =>
      !_books.closing &&
      widget.services.bookModuleEnabled(BookKind.text) &&
      _books.kindAllowed(BookKind.text) &&
      (BookConfiguredChapterTranslation.available(_books) ||
          _localProvider != null);

  ConfiguredChapterProvider? get _localProvider {
    final assistant = _books.readingAssistant;
    if (assistant?.supports(BookAssistantPurpose.translation) != true) {
      return null;
    }
    return (id: assistant!.provider.id, label: assistant.provider.label);
  }

  Future<Map<String, String>> _configuredProviders(
    Book book, [
    CancellationToken? token,
  ]) async {
    try {
      final providers = await BookConfiguredChapterTranslation.resolveProviders(
        _books,
        book,
        () {
          token?.check();
          if (!mounted || !_allowed(book)) throw const RequestCancelled();
        },
      );
      return {
        for (final provider in providers.values) provider.id: provider.label,
      };
    } on Exception {
      return {};
    }
  }

  bool _allowed(Book book) =>
      _enabled &&
      !_books.store.vault.isPrivate(book.id) &&
      _books.bookAllowed(book);

  @override
  void initState() {
    super.initState();
    _items = _load();
    _changes.addListener(_refresh);
  }

  @override
  void dispose() {
    _changes.removeListener(_refresh);
    _loadToken?.cancel();
    super.dispose();
  }

  void _refresh() {
    if (!mounted) return;
    final items = _load();
    setState(() {
      _items = items;
    });
  }

  Future<List<_TaskItem>?> _load() async {
    _loadToken?.cancel();
    _loadToken = null;
    if (!_enabled) return const [];
    final token = _loadToken = CancellationToken();
    try {
      return await _books.runChapterModelWork(token, _readTasks);
    } on RequestCancelled {
      return const [];
    } on Exception {
      return token.isCancelled || !_enabled ? const [] : null;
    } finally {
      if (identical(_loadToken, token)) _loadToken = null;
    }
  }

  Future<List<_TaskItem>> _readTasks(CancellationToken active) async {
    await _books.ensureSourceRiskLoaded();
    active.check();
    await _books.store.vault.ensureLoaded();
    active.check();
    final ids = await _tasks.publicBookIds();
    active.check();
    if (ids.isEmpty || !_enabled) return const [];
    final shelf = await _books.store.shelf();
    active.check();
    final detached = await _books.store.detachedShelf();
    active.check();
    final result = <_TaskItem>[];
    for (final entry in [...shelf, ...detached]) {
      final book = entry.book;
      if (!ids.remove(book.id) ||
          book.kind != BookKind.text ||
          !_allowed(book)) {
        continue;
      }
      List<BookTranslationTask> records;
      try {
        records = await _tasks.list(book, () {
          active.check();
          if (!_allowed(book)) throw const RequestCancelled();
        });
      } on RequestCancelled {
        active.check();
        continue;
      }
      final titles = {
        for (final chapter in entry.chapters) chapter.id: chapter.title,
      };
      final configured = records.any((task) => task.configured)
          ? await _configuredProviders(book, active)
          : const <String, String>{};
      final local = _localProvider;
      active.check();
      for (final task in records) {
        final title = task.whole ? '整书翻译' : titles[task.chapterId];
        final provider = task.configured
            ? configured[task.providerId]
            : local?.id == task.providerId
            ? local?.label
            : null;
        if (title == null || _books.policy.textAllowed(title)) {
          result.add((
            book: book,
            task: task,
            title: title,
            provider: provider,
          ));
        }
      }
    }
    return result..sort((a, b) => b.task.updated.compareTo(a.task.updated));
  }

  Future<void> _open(_TaskItem item) async {
    final (:book, :task, title: _, provider: _) = item;
    if (_opening || !_allowed(book)) return;
    setState(() => _opening = true);
    try {
      final providerAvailable = task.configured
          ? (await _configuredProviders(book)).containsKey(task.providerId)
          : _localProvider?.id == task.providerId;
      if (!mounted || !_allowed(book)) return;
      if (!providerAvailable) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('原翻译配置已变化，请重新选择任务')));
        return;
      }
      if (task.configured && task.whole) {
        await showLibraryWholeTranslation(
          context,
          books: _books,
          book: book,
          platform: widget.services.platform,
          previous: task,
        );
        return;
      }
      final entry = await _books.store.entry(book);
      final catalog = entry?.chapters ?? const <BookChapter>[];
      final chapter = task.whole
          ? catalog.firstOrNull
          : catalog.where((part) => part.id == task.chapterId).firstOrNull;
      final ready =
          chapter != null &&
          _books.policy.textAllowed(chapter.title) &&
          await _books.store.provenTextFingerprint(book, chapter) != null;
      if (!mounted || !_allowed(book)) return;
      if (!ready) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('请先补齐此任务的离线章节')));
        return;
      }
      final route = BookPageRoute<void>(
        edgeBack: false,
        builder: (_) => BookVaultGate(
          store: _books.store,
          bookId: book.id,
          builder: (_) => BookReaderPage(
            repository: _books,
            book: book,
            chapters: catalog,
            initial: chapter,
            platform: widget.services.platform,
            initialTranslation: task,
          ),
        ),
      );
      await Navigator.of(context).push(route);
      await route.completed;
    } on Exception {
      if (mounted && _allowed(book)) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('暂时无法打开翻译任务')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _opening = false;
          _items = _load();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
    length: 2,
    child: Scaffold(
      appBar: AppBar(
        title: const Text('阅读助手任务'),
        bottom: const TabBar(
          tabs: [
            Tab(text: '翻译'),
            Tab(text: '阶段写作'),
          ],
        ),
      ),
      body: TabBarView(
        children: [
          _translationList(),
          BookWorkStageTasksPane(services: widget.services),
        ],
      ),
    ),
  );

  Widget _translationList() => _enabled
      ? FutureBuilder(
          future: _items,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final items = snapshot.data;
            if (items == null) {
              return const Center(child: Text('读取翻译任务失败'));
            }
            final entries = items.where((item) => _allowed(item.book)).toList();
            if (entries.isEmpty) {
              return const Center(child: Text('书架中还没有翻译任务'));
            }
            return ListView.separated(
              itemCount: entries.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) => _tile(entries[index]),
            );
          },
        )
      : const Center(child: Text('网络小说或阅读助手暂不可用'));

  Widget _tile(_TaskItem item) {
    final task = item.task;
    return ListTile(
      title: Text(item.book.title),
      subtitle: Text(
        [
          item.title ?? '原章节暂不可用',
          if (task.sourceLanguage case final source?)
            '$source → ${task.language}'
          else
            task.language,
          item.provider ?? '原服务暂不可用',
          task.completed
              ? '已完成'
              : '${task.completedChapters} / ${task.chapterCount} 章',
        ].join(' · '),
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: _opening || item.provider == null || item.title == null
          ? null
          : () => _open(item),
    );
  }
}

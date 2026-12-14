import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/platform_services.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../settings/presentation/model_scene_bindings_page.dart';
import '../../supervision/domain/supervision_rules.dart';
import '../application/book_chapter_writer.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_assistant.dart';
import '../domain/book_chapter_writing.dart';
import 'book_configured_request_dialog.dart';
import 'book_configured_translation_flow.dart';
import 'book_model_preflight_dialog.dart';
import 'reader_style.dart';
import 'reader_pagination.dart';

Future<void> openChapterWriting(
  BuildContext context,
  BooksRepository books,
  Book book, {
  String? initialId,
  PlatformServices? platform,
}) => Navigator.of(context).push<void>(
  MaterialPageRoute(
    builder: (_) => _ChapterWritingPage(books, book, initialId, platform),
  ),
);

final class _ChapterWritingPage extends StatefulWidget {
  const _ChapterWritingPage(
    this.books,
    this.book,
    this.initialId,
    this.platform,
  );
  final BooksRepository books;
  final Book book;
  final String? initialId;
  final PlatformServices? platform;
  @override
  State<_ChapterWritingPage> createState() => _ChapterWritingState();
}

typedef _Target = ({int index, BookChapter chapter, bool saved});

final class _ChapterWritingState extends State<_ChapterWritingPage> {
  BooksRepository get books => widget.books;
  Book get book => widget.book;
  final token = CancellationToken();
  final direction = TextEditingController(),
      title = TextEditingController(),
      body = TextEditingController();
  late final writer = BookChapterWriter(books, book, token, () => mounted);
  late final changes = Listenable.merge([
    books.policy,
    books.moduleChanges,
    books.sourceRiskChanges,
    books.store.vault,
    books.readingCleanup,
    books.modelSharingPolicy?.call(),
  ]);
  var mode = ChapterWritingMode.next;
  List<_Target> missing = [], available = [];
  List<WrittenChapter> drafts = [];
  _Target? selected;
  ChapterWritingSession? session;
  String? error;
  bool busy = false;
  bool get local =>
      books.readingAssistant?.supports(BookAssistantPurpose.creative) == true;
  bool get configured =>
      books.modelBindings != null &&
      books.configuredAssistant != null &&
      books.modelSharingPolicy != null;
  bool get private => books.store.vault.isPrivate(book.id);
  List<_Target> get choices =>
      mode == ChapterWritingMode.gap ? missing : available;

  @override
  void initState() {
    super.initState();
    changes.addListener(_accessChanged);
    unawaited(_load());
  }

  bool _allowed() {
    try {
      writer.check();
      return true;
    } on Exception {
      return false;
    }
  }

  void _accessChanged() {
    if (!mounted) return;
    if (!_allowed() ||
        private ||
        !books.policy.textAllowed(body.text) ||
        !books.policy.textAllowed(title.text) ||
        available
            .followedBy(missing)
            .any((t) => !books.policy.textAllowed(t.chapter.title))) {
      token.cancel();
    }
    setState(() {});
  }

  @override
  void dispose() {
    changes.removeListener(_accessChanged);
    token.cancel();
    direction.dispose();
    title.dispose();
    body.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } on ContentBlocked {
      error = '当前内容或阅读权限不允许使用这份材料。';
    } on FormatException catch (e) {
      error = e.message;
    } on RequestCancelled {
      error = '操作已取消。';
    } on Exception {
      error = '无法完成本次写作，请检查模型配置和参考章节。';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _load() => _run(() async {
    drafts = await writer.list();
    if (private) return;
    final entry =
        await books.store.entry(book) ?? await books.store.detachedEntry(book);
    final saved = await books.store.savedText(book);
    final blocked = await books.store.readBookValue(
      book,
      'books_download_blocked:${book.id}',
    );
    writer.check();
    missing = [];
    available = [];
    if (entry != null) {
      final visible = books
          .visibleCatalogChapters(book, entry.chapters)
          .toSet();
      for (final (i, chapter) in entry.chapters.indexed) {
        final id = chapter.id;
        if (blocked is Map && blocked.containsKey(id)) continue;
        if (!visible.contains(chapter)) continue;
        final target = (index: i, chapter: chapter, saved: saved.contains(id));
        (target.saved ? available : missing).add(target);
      }
    }
    if (widget.initialId == null && missing.isNotEmpty) {
      mode = ChapterWritingMode.gap;
    }
    _choose(mode);
  });

  void _choose(ChapterWritingMode value) {
    mode = value;
    selected =
        choices.where((t) => t.chapter.id == widget.initialId).firstOrNull ??
        (mode == ChapterWritingMode.gap
            ? choices.firstOrNull
            : choices.lastOrNull);
    error = null;
  }

  Future<void> _pick() async {
    final rows = choices;
    final match = await showDialog<_Target>(
      context: context,
      builder: (context) {
        var filtered = rows;
        return StatefulBuilder(
          builder: (context, update) => ListenableBuilder(
            listenable: changes,
            builder: (context, _) => !_allowed()
                ? const AlertDialog(content: Text('当前阅读权限已变化'))
                : AlertDialog(
                    title: Text(
                      mode == ChapterWritingMode.gap ? '选择缺失章节' : '选择参考章节',
                    ),
                    content: SizedBox(
                      width: 460,
                      height: 380,
                      child: Column(
                        children: [
                          TextField(
                            decoration: const InputDecoration(
                              labelText: '搜索序号或标题',
                            ),
                            onChanged: (query) => update(() {
                              final q = query.trim();
                              final number = int.tryParse(q);
                              filtered = q.isEmpty
                                  ? rows
                                  : rows
                                        .where(
                                          (t) =>
                                              t.index + 1 == number ||
                                              t.chapter.title.contains(q),
                                        )
                                        .toList();
                            }),
                          ),
                          Expanded(
                            child: ListView.builder(
                              itemCount: filtered.length,
                              itemBuilder: (context, i) {
                                final row = filtered[i];
                                return ListTile(
                                  title: Text(
                                    '${row.index + 1} · ${row.chapter.title}',
                                  ),
                                  onTap: () => Navigator.pop(context, row),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('取消'),
                      ),
                    ],
                  ),
          ),
        );
      },
    );
    if (mounted && match != null && _allowed()) {
      setState(() => selected = match);
    }
  }

  Future<void> _generate(bool useLocal) => _run(() async {
    final target = selected!;
    final request = await writer.prepare(mode, target.chapter.id);
    request.check();
    final instruction = direction.text.trim().isEmpty
        ? '保持原作的人物关系与叙事视角，写出连贯的一章。'
        : direction.text.trim();
    final material = request.prompt;
    if (!mounted) return;
    String? result;
    if (useLocal) {
      result = await request.generateLocal(instruction);
    } else {
      final plan = await showBookModelPreflight(
        context,
        authorization: request.authorization,
        chapter: target.chapter.title,
        selectionLength: material.characters,
        selectionLabel: mode == ChapterWritingMode.gap ? '相邻章节摘录' : '章节末尾摘录',
        changes: changes,
        allowed: _allowed,
        initialScene: ModelScene.rewrite,
        fixedScene: true,
        canPrepare: request.supports,
      );
      if (plan == null || !mounted || !_allowed()) return;
      final selection = request.open(plan);
      result = await showBookConfiguredFixedRequest(
        context,
        selection,
        changes,
        input: instruction,
        canDispatch: () => canDispatchBookModelWork(
          widget.platform,
          () =>
              _allowed() &&
              (WidgetsBinding.instance.lifecycleState ??
                      AppLifecycleState.resumed) ==
                  AppLifecycleState.resumed,
        ),
      );
      if (result == null) return;
      await selection.revalidate();
    }
    await request.verify();
    request.check(result);
    if (!mounted) return;
    session = request;
    title.text = mode == ChapterWritingMode.next
        ? '${target.chapter.title} · 续篇'
        : target.chapter.title;
    body.text = result;
  });

  Future<void> _save() => _run(() async {
    await session!.save(title.text, body.text);
    drafts = await writer.list();
    if (!mounted) return;
    session = null;
    body.clear();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('已保存到本书的 AI 章节')));
  });

  Future<void> _remove(WrittenChapter entry) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('删除这份 AI 章节？'),
        content: const Text('书源原文和下载计划会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await _run(() async {
      await writer.remove(entry);
      drafts = await writer.list();
    });
  }

  Future<void> _read(WrittenChapter entry) async {
    final raw = await books.store.read(readerPreferencesKey);
    final style = ReaderPreferences.fromJson(raw is Map ? raw : const {});
    if (!mounted || !_allowed()) return;
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (context) => ListenableBuilder(
          listenable: changes,
          builder: (context, _) {
            if (!_allowed() ||
                !books.policy.textAllowed(entry.text) ||
                !books.policy.textAllowed(entry.title)) {
              return const Scaffold(body: Center(child: Text('阅读权限已变化')));
            }
            final palette = style.paper.palette(Theme.of(context).colorScheme);
            return Scaffold(
              backgroundColor: palette.paper,
              appBar: AppBar(
                title: Text('${entry.mode.label} · ${entry.title}'),
              ),
              body: SafeArea(
                child: ReaderViewport(
                  text: entry.text,
                  titleLength: 0,
                  style: style.bodyStyle.copyWith(color: palette.ink),
                  palette: palette,
                  mode: ReaderTurnMode.scroll,
                  animate: false,
                  texture: style.texture,
                  margin: style.margin,
                  paragraphSpacing: style.paragraphSpacing,
                  initial: readerProgress(0),
                  onProgress: (_) {},
                  canCross: (_) => false,
                  onBoundary: (_) {},
                  onSelection: (_) {},
                  onAnnotate: null,
                  onMark: (_, _) {},
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _discard({bool leave = false}) async {
    if (busy || session == null) return;
    final discard = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('放弃未保存的草稿？'),
        content: const Text('放弃后，刚才编辑的内容将丢失。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('放弃草稿'),
          ),
        ],
      ),
    );
    if (!mounted || discard != true) return;
    setState(() {
      session = null;
      body.clear();
      title.clear();
      error = null;
    });
    if (leave) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: session == null || !_allowed(),
    onPopInvokedWithResult: (popped, _) {
      if (!popped) unawaited(_discard(leave: true));
    },
    child: Scaffold(
      appBar: AppBar(
        title: const Text('AI 续写与补章'),
        actions: [
          if (configured && !private && _allowed())
            IconButton(
              tooltip: '本书模型设置',
              onPressed: busy
                  ? null
                  : () => Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ModelSceneBindingsPage(
                          bindings: books.modelBindings!.forBook(
                            books.store,
                            book,
                          ),
                          supervision: books.policy.supervision,
                          allowed: _allowed,
                          accessChanges: changes,
                        ),
                      ),
                    ),
              icon: const Icon(Icons.tune),
            ),
        ],
      ),
      body: SafeArea(
        child: !_allowed()
            ? const Center(child: Text('阅读权限已变化，请重新打开'))
            : Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: ListView(
                    padding: const EdgeInsets.all(16),
                    children: [
                      Text(
                        book.title,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 8),
                      const Text('生成内容会标记为 AI 创作，单独保存。原文、缺章标记和下载计划保持不变。'),
                      const SizedBox(height: 16),
                      if (busy) const LinearProgressIndicator(),
                      if (error != null)
                        Text(
                          error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      if (private)
                        const Text('私密书架仅可阅读已保存的稿件。')
                      else if (session != null) ...[
                        TextField(
                          enabled: !busy,
                          controller: title,
                          maxLength: 300,
                          decoration: const InputDecoration(labelText: '章节标题'),
                        ),
                        TextField(
                          enabled: !busy,
                          controller: body,
                          maxLength: 24000,
                          minLines: 7,
                          maxLines: 16,
                          decoration: const InputDecoration(
                            labelText: '核对并编辑 AI 草稿',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            FilledButton(
                              onPressed: busy ? null : _save,
                              child: const Text('保存为 AI 章节'),
                            ),
                            TextButton(
                              onPressed: busy ? null : _discard,
                              child: const Text('放弃草稿'),
                            ),
                          ],
                        ),
                      ] else if (available.isEmpty && !busy)
                        const Text('请先下载至少一个可核验的原文章节，作为写作参考。')
                      else ...[
                        Wrap(
                          spacing: 8,
                          children: [
                            for (final value in ChapterWritingMode.values)
                              ChoiceChip(
                                label: Text(value.label),
                                selected: value == mode,
                                onSelected: busy
                                    ? null
                                    : (_) => setState(() => _choose(value)),
                              ),
                          ],
                        ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            selected?.chapter.title ?? '当前目录没有可补写的缺章',
                          ),
                          subtitle: Text(switch (mode) {
                            ChapterWritingMode.gap =>
                              '参考缺章前后的离线片段，共有 ${missing.length} 章未下载',
                            ChapterWritingMode.finish => '接着本章结尾写，保存新增部分',
                            ChapterWritingMode.next => '从所选章节的结尾开始写下一章',
                          }),
                          trailing: const Icon(Icons.expand_more),
                          onTap: busy || choices.isEmpty ? null : _pick,
                        ),
                        TextField(
                          controller: direction,
                          enabled: !busy,
                          maxLength: 500,
                          minLines: 2,
                          maxLines: 4,
                          decoration: const InputDecoration(
                            labelText: '写作要求（可选）',
                            hintText: '例如，从上一章结尾的来信写起',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            if (configured)
                              FilledButton.icon(
                                onPressed: busy || selected == null
                                    ? null
                                    : () => _generate(false),
                                icon: const Icon(Icons.auto_awesome),
                                label: const Text('核对材料并生成'),
                              ),
                            if (local)
                              OutlinedButton(
                                onPressed: busy || selected == null
                                    ? null
                                    : () => _generate(true),
                                child: const Text('用本机助手生成'),
                              ),
                          ],
                        ),
                        if (configured) const Text('使用本书的改写模型。发送前可核对实际摘录和用量。'),
                      ],
                      const Divider(height: 32),
                      Text(
                        '已保存的 AI 章节 · ${drafts.length}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      for (final entry in drafts)
                        if (books.policy.textAllowed(entry.title) &&
                            books.policy.textAllowed(entry.text))
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(entry.title),
                            subtitle: Text(
                              '${entry.mode.label} · ${entry.text.characters.length} 字',
                            ),
                            onTap: busy ? null : () => _read(entry),
                            trailing: IconButton(
                              tooltip: '删除这份稿件',
                              onPressed: busy ? null : () => _remove(entry),
                              icon: const Icon(Icons.delete_outline),
                            ),
                          ),
                    ],
                  ),
                ),
              ),
      ),
    ),
  );
}

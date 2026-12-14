import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/protected_book_export.dart';
import '../../books/data/book_offline_export.dart' show BookTextExportFormat;
import '../../books/domain/book.dart' show BookKind;
import '../../books/domain/book_story_entry.dart';
import '../../books/domain/rich_document_access.dart';
import '../../books/domain/rich_work_history.dart';
import '../../books/presentation/book_chapter_version_dialog.dart';
import '../../books/presentation/book_export_format_dialog.dart';
import '../application/publication_library.dart';
import '../domain/publication.dart';
import 'publication_dialogs.dart';

Future<bool> adoptPublicationDraft(
  BuildContext context,
  PublicationEditionSession session,
  RichTextEdit edit,
  void Function() visible,
  Listenable changes,
) async {
  Widget wrap(Widget child) => _access(session, changes, child);
  visible();
  final history = await session.history();
  if (!context.mounted || !session.allowed) return false;
  final names = history.branches.values.toList();
  final selection = names.isEmpty
      ? 0
      : await choosePublicationValue(
          context,
          '采用到 ${session.format.label} 分支',
          List.generate(names.length + 1, (index) => index),
          (index) => index == 0 ? '新建分支' : names[index - 1].name,
          wrap: wrap,
        );
  if (selection == null || !context.mounted || !session.allowed) return false;
  final name = selection == 0
      ? await publicationPrompt(context, '分支名称', limit: 80, wrap: wrap)
      : null;
  if (selection == 0 && name == null || !context.mounted) return false;
  await session.adopt(
    edit,
    branch: selection == 0 ? null : names[selection - 1],
    newName: name,
    visible: visible,
  );
  return true;
}

typedef ReadPublicationEdition =
    Future<void> Function(
      BuildContext context,
      String version,
      String label,
      int section,
      void Function() visible,
    );
typedef SavePublicationEdition =
    Future<void> Function(
      String version,
      String label,
      void Function() visible,
      BookTextExportFormat? textFormat,
    );

Future<void> showPublicationEditionHistory(
  BuildContext context, {
  required PublicationEditionSession session,
  required Listenable changes,
  required int readThrough,
  required ReadPublicationEdition read,
  required SavePublicationEdition save,
}) async {
  final history = await session.history();
  if (!context.mounted || !session.allowed) return;
  if (!history.branches.values.any((branch) => branch.head != null)) {
    await showDialog<void>(
      context: context,
      builder: (dialog) => _access(
        session,
        changes,
        AlertDialog(
          title: const Text('阅读分支'),
          content: const Text('从阅读器选区采用一次创意改写，即可建立分支。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
    return;
  }
  final branch = await choosePublicationValue(
    context,
    '阅读分支',
    history.branches.values.where((branch) => branch.head != null).toList(),
    (branch) => branch.name,
    confirmSingle: true,
    wrap: (child) => _access(session, changes, child),
  );
  if (branch == null || !context.mounted || !session.allowed) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _access(
      session,
      changes,
      _PublicationVersions(
        session,
        changes,
        history,
        branch,
        readThrough,
        read,
        save,
      ),
    ),
  );
}

Widget _access(
  PublicationEditionSession session,
  Listenable changes,
  Widget child,
) => ListenableBuilder(
  listenable: changes,
  child: child,
  builder: (context, child) {
    if (session.allowed) return child!;
    final route = ModalRoute.of(context);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route != null && route.isActive && route is PopupRoute) {
        route.navigator?.removeRoute(route);
      }
    });
    return const SizedBox.shrink();
  },
);

final class _PublicationVersions extends StatefulWidget {
  const _PublicationVersions(
    this.session,
    this.changes,
    this.history,
    this.branch,
    this.readThrough,
    this.read,
    this.save,
  );
  final PublicationEditionSession session;
  final Listenable changes;
  final RichWorkHistory history;
  final RichWorkBranch branch;
  final int readThrough;
  final ReadPublicationEdition read;
  final SavePublicationEdition save;

  @override
  State<_PublicationVersions> createState() => _PublicationVersionsState();
}

final class _PublicationVersionsState extends State<_PublicationVersions> {
  late RichWorkHistory _history = widget.history;
  late String _selected = widget.branch.head!;
  bool _busy = false;
  String? _notice;
  RichWorkBranch get _branch => _history.branches[widget.branch.id]!;
  PublicationEditionSession get _session => widget.session;
  String get _formatLabel =>
      _session.format.isKindle ? 'Kindle' : _session.format.label;

  void _visible() {
    if (!mounted) throw const RequestCancelled();
    _session.check();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await action();
    } on RequestCancelled {
      return;
    } on BookExportCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted) setState(() => _notice = error.message);
    } on Exception {
      if (mounted && _session.allowed) setState(() => _notice = '此版本暂不可用');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _fork() async {
    final name = await publicationPrompt(
      context,
      '分支名称',
      limit: 80,
      wrap: (child) => _access(_session, widget.changes, child),
    );
    if (name == null || !mounted) return;
    final result = await _session.fork(name, _selected, _visible);
    if (mounted) {
      setState(() {
        _history = result;
        _notice = '已新建分支「$name」';
      });
    }
  }

  Future<void> _showStory(int section) async {
    final history = await showDialog<RichWorkHistory>(
      context: context,
      builder: (_) => _access(
        _session,
        widget.changes,
        _PublicationEditionStory(
          _session,
          widget.changes,
          _history,
          _branch,
          _selected,
          section,
          widget.readThrough,
        ),
      ),
    );
    if (history != null && mounted) {
      setState(() {
        final wasHead = _branch.head == _selected;
        _history = history;
        if (wasHead) _selected = _branch.head!;
      });
    }
  }

  Future<void> _save(String label, {bool text = false}) async {
    BookTextExportFormat? format;
    if (text) {
      format = await chooseOfflineBookExportFormat(
        context,
        BookKind.text,
        title: '另存选定版本',
        description: '按当前版本的目录顺序组装全文。',
        wrap: (child) => _access(_session, widget.changes, child),
      );
      if (format == null || !mounted) return;
    }
    await widget.save(_selected, label, _visible, format);
    if (mounted) {
      setState(
        () =>
            _notice = '已另存 ${format?.extension.toUpperCase() ?? _formatLabel}',
      );
    }
  }

  List<Widget> _actions(String label, int section) => [
    TextButton(
      onPressed: () => Navigator.pop(context),
      child: const Text('关闭'),
    ),
    TextButton(
      onPressed: _busy ? null : () => _run(_fork),
      child: const Text('从此版本新建分支'),
    ),
    TextButton(
      onPressed: _busy ? null : () => _run(() => _showStory(section)),
      child: const Text('设定与提纲'),
    ),
    if (_session.exportAllowed) ...[
      FilledButton.tonal(
        onPressed: _busy ? null : () => _run(() => _save(label, text: true)),
        child: const Text('另存文本'),
      ),
      FilledButton.tonal(
        onPressed: _busy ? null : () => _run(() => _save(label)),
        child: Text('另存 $_formatLabel'),
      ),
    ],
    FilledButton(
      onPressed: _busy
          ? null
          : () => _run(
              () => widget.read(context, _selected, label, section, _visible),
            ),
      child: const Text('阅读此版本'),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final versions = _history.lineage(_branch.head).toList();
    final offset = versions.indexWhere((version) => version.id == _selected);
    final label = '${_branch.name} · 版本 ${versions.length - offset}';
    final patch = _history
        .lineage(_selected)
        .map((version) => version.patch)
        .nonNulls
        .first;
    final section = patch.section;
    return AlertDialog(
      title: Text(_branch.name),
      scrollable: true,
      content: SizedBox(
        width: 560,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButton<String>(
              value: _selected,
              items: [
                for (final (index, version) in versions.indexed)
                  DropdownMenuItem(
                    value: version.id,
                    child: Text('版本 ${versions.length - index}'),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                      if (value != null) _selected = value;
                      _notice = null;
                    }),
            ),
            Text(_session.chapters[section]),
            const SizedBox(height: 12),
            const Text('原文选区'),
            SelectableText(patch.quote),
            const SizedBox(height: 12),
            const Text('改写'),
            SelectableText(patch.replacement),
            if (_busy && ModalRoute.isCurrentOf(context) == true)
              const LinearProgressIndicator(),
            if (_notice case final notice?) Text(notice),
          ],
        ),
      ),
      actions: _actions(label, section),
    );
  }
}

final class _PublicationEditionStory extends StatefulWidget {
  const _PublicationEditionStory(
    this.session,
    this.changes,
    this.history,
    this.branch,
    this.version,
    this.section,
    this.readThrough,
  );
  final PublicationEditionSession session;
  final Listenable changes;
  final RichWorkHistory history;
  final RichWorkBranch branch;
  final String version;
  final int section, readThrough;

  @override
  State<_PublicationEditionStory> createState() =>
      _PublicationEditionStoryState();
}

final class _PublicationEditionStoryState
    extends State<_PublicationEditionStory> {
  late RichWorkHistory _history = widget.history;
  late String _version = widget.version;
  bool _allChapters = false;
  bool _busy = false;
  String? _error;
  RichWorkBranch get _branch => _history.branches[widget.branch.id]!;
  bool get _editable => _version == _branch.head && !_busy;
  PublicationEditionSession get _session => widget.session;
  String get _unit => _session.format == PublicationFormat.pdf ? '页' : '章';

  void _visible() {
    if (!mounted) throw const RequestCancelled();
    _session.check();
  }

  Future<void> _edit(BookStoryEntryKind kind, [RichWorkFact? existing]) async {
    final entry = await showBookStoryEditor(
      context,
      kind: kind,
      revision: _history.view(_version).textDigest,
      allowed: () => mounted && _session.allowed,
      accessChanges: widget.changes,
      existing: existing?.entry,
      chapterLimit: _session.chapters.length,
      pageRange: _session.format == PublicationFormat.pdf,
    );
    if (entry == null || !mounted) return;
    await _write(entry, existing: existing);
  }

  Future<void> _write(
    BookStoryEntry entry, {
    RichWorkFact? existing,
    bool? locked,
  }) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final updated = await _session.saveStory(
        _branch,
        widget.section,
        entry,
        expected: existing?.entry.digest,
        locked: locked,
        visible: _visible,
      );
      if (mounted) {
        setState(() {
          _history = updated;
          _version = _branch.head!;
        });
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } on Exception {
      if (mounted && _session.allowed) setState(() => _error = '暂时无法保存设定');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _factTile(RichWorkFact fact, BookStoryReview review) {
    final entry = fact.entry;
    final labels = [
      '第 ${fact.section + 1} $_unit',
      if (entry.perspective.isNotEmpty) entry.perspective,
      review.label,
      if (entry.locked) '已锁定',
    ].join(' · ');
    return ListTile(
      title: Text(entry.displayTitle),
      subtitle: Text('$labels\n${entry.content}'),
      onTap: _editable ? () => _edit(entry.kind, fact) : null,
      trailing: _editable
          ? IconButton(
              tooltip: entry.locked ? '解除锁定' : '锁定条目',
              icon: Icon(entry.locked ? Icons.lock : Icons.lock_open_outlined),
              onPressed: () =>
                  _write(entry, existing: fact, locked: !entry.locked),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final version = _history.view(_version);
    final until = _allChapters
        ? _session.chapters.length - 1
        : widget.readThrough < widget.section
        ? widget.section
        : widget.readThrough;
    final shown = version.facts.values
        .where(
          (fact) =>
              fact.section <= until && fact.entry.visibleThrough(until + 1),
        )
        .toList();
    final review = reviewBookStory(
      shown.map((fact) => (entry: fact.entry, revision: version.textDigest)),
    );
    return AlertDialog(
      title: const Text('设定与提纲'),
      scrollable: true,
      content: SizedBox(
        width: 560,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SwitchListTile(
              title: Text(_unit == '页' ? '显示全部页面' : '显示全部章节'),
              subtitle: Text('当前范围截至第 ${until + 1} $_unit'),
              value: _allChapters,
              onChanged: (value) => setState(() => _allChapters = value),
            ),
            if (shown.isEmpty) const Text('当前范围没有设定或提纲'),
            for (final fact in shown) _factTile(fact, review[fact.entry.id]!),
            if (_busy) const LinearProgressIndicator(),
            if (_error case final error?) Text(error),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, _history),
          child: const Text('关闭'),
        ),
        TextButton(
          onPressed: _editable ? () => _edit(BookStoryEntryKind.outline) : null,
          child: const Text('添加提纲'),
        ),
        FilledButton(
          onPressed: _editable ? () => _edit(BookStoryEntryKind.fact) : null,
          child: const Text('添加设定'),
        ),
      ],
    );
  }
}

part of 'book_chapter_version_dialog.dart';

Future<bool?> chooseRecoveredAdoption(
  BuildContext context,
  bool Function() allowed,
  Listenable accessChanges,
) => showDialog<bool>(
  context: context,
  builder: (dialog) => _versionAccess(
    allowed,
    accessChanges,
    SimpleDialog(
      title: const Text('采用改写'),
      children: [
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog, true),
          child: const Text('继续此分支'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog, false),
          child: const Text('另存恢复分支'),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(dialog),
          child: const Text('取消'),
        ),
      ],
    ),
  ),
);

Future<void> showArchivedBookHistory(
  BuildContext context, {
  required BooksRepository books,
  required Book book,
  required BookChapter chapter,
  required bool Function() allowed,
  required Listenable accessChanges,
  required OpenWorkReading openReading,
}) async {
  void require() {
    if (!allowed()) throw const RequestCancelled();
  }

  final library = books.localBooks;
  final work = await library.archivedWork(book, require);
  if (!context.mounted || !allowed()) return;
  final branch = await _selectArchivedBranch(
    context,
    work,
    library.policy.textAllowed,
    allowed,
    accessChanges,
  );
  if (branch == null || !context.mounted || !allowed()) return;
  final selected = await _selectArchivedChange(
    context,
    branch,
    chapter,
    library.policy.textAllowed,
    allowed,
    accessChanges,
  );
  if (selected == null || !context.mounted || !allowed()) return;
  final (number, change) = selected;
  Future<void> read(BuildContext current) async {
    if (!allowed()) return;
    await openReading(
      current,
      BookWorkReading.fromArchive(
        books: books,
        book: book,
        work: work,
        branch: branch,
        version: number,
      ),
    );
  }

  if (change == null) {
    await read(context);
    return;
  }
  await _compareArchivedChange(
    context,
    library,
    book,
    work,
    branch,
    change,
    number,
    allowed,
    accessChanges,
    read,
  );
}

Future<void> _compareArchivedChange(
  BuildContext context,
  LocalBookLibrary library,
  Book book,
  BookWorkArchive work,
  ArchivedWorkBranch branch,
  ArchivedWorkChange change,
  int number,
  bool Function() allowed,
  Listenable accessChanges,
  Future<void> Function(BuildContext) read,
) async {
  void require() {
    if (!allowed()) throw const RequestCancelled();
  }

  final original = await library.archivedText(
    book,
    work,
    change.original,
    require,
  );
  final modified = await library.archivedText(
    book,
    work,
    change.modified,
    require,
  );
  if (!context.mounted || !allowed()) return;
  final chapter = branch.chapters.indexWhere(
    (item) => item.id == change.chapter,
  );
  final notes = change.notes
      .where((note) => library.policy.textAllowed(note.searchable))
      .toList();
  final title = branch.chapters[chapter].title;
  await showDialog<void>(
    context: context,
    builder: (_) => _versionAccess(
      allowed,
      accessChanges,
      _VersionCompare(
        '$title · 版本 $number',
        original,
        modified,
        readEdition: read,
        showStory: notes.isEmpty
            ? null
            : (current) => showDialog<void>(
                context: current,
                builder: (dialog) => _versionAccess(
                  allowed,
                  accessChanges,
                  _ArchivedWorkNotes(
                    change.chapterRevision,
                    notes,
                    chapter + 1,
                  ),
                ),
              ),
      ),
    ),
  );
}

Future<ArchivedWorkBranch?> _selectArchivedBranch(
  BuildContext context,
  BookWorkArchive work,
  bool Function(String) textAllowed,
  bool Function() allowed,
  Listenable accessChanges,
) async {
  final branches = work.branches
      .where((branch) => textAllowed(branch.name))
      .toList(growable: false);
  if (branches.length < 2) return branches.singleOrNull;
  return showDialog<ArchivedWorkBranch>(
    context: context,
    builder: (dialog) => _versionAccess(
      allowed,
      accessChanges,
      SimpleDialog(
        title: const Text('选择恢复的分支'),
        children: [
          for (final item in branches)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, item),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.name),
                  if (item.archived) const Text('已归档'),
                  if (item.fork case final fork? when textAllowed(fork.branch))
                    Text(
                      '从「${fork.branch}」分出',
                      style: Theme.of(dialog).textTheme.bodySmall,
                    ),
                ],
              ),
            ),
        ],
      ),
    ),
  );
}

Future<(int, ArchivedWorkChange?)?> _selectArchivedChange(
  BuildContext context,
  ArchivedWorkBranch branch,
  BookChapter chapter,
  bool Function(String) textAllowed,
  bool Function() allowed,
  Listenable accessChanges,
) async {
  final titles = {
    for (final item in branch.chapters)
      if (textAllowed(item.title) && textAllowed(item.origin))
        item.id: item.title,
  };
  final all = [
    for (final (position, change) in branch.history.indexed)
      if (titles.containsKey(change.chapter)) (position + 1, change),
  ];
  final current = all
      .where((item) => item.$2.chapter == chapter.uri.fragment)
      .toList();
  var showAll = false;
  return showDialog<(int, ArchivedWorkChange?)>(
    context: context,
    builder: (dialog) => _versionAccess(
      allowed,
      accessChanges,
      StatefulBuilder(
        builder: (context, setState) {
          final history = showAll ? all : current;
          return AlertDialog(
            title: Text('${branch.name} · 作品包历史'),
            content: SizedBox(
              width: 500,
              height: 180,
              child: history.isEmpty
                  ? Text(showAll ? '此分支没有改写记录。' : '本章没有改写记录。')
                  : ListView.builder(
                      itemCount: history.length,
                      itemBuilder: (_, index) {
                        final revision = history[history.length - index - 1];
                        final title = titles[revision.$2.chapter];
                        return SimpleDialogOption(
                          onPressed: () => Navigator.pop(dialog, revision),
                          child: Text(
                            revision.$2.restoredFrom != null
                                ? '版本 ${revision.$1} · 回退'
                                : showAll
                                ? '$title · 版本 ${revision.$1}'
                                : '版本 ${revision.$1}',
                          ),
                        );
                      },
                    ),
            ),
            actions: [
              if (all.length > current.length)
                TextButton(
                  onPressed: () => setState(() => showAll = !showAll),
                  child: Text(showAll ? '仅本章' : '查看全部章节历史'),
                ),
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('关闭'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.pop(dialog, (branch.history.length, null)),
                child: const Text('阅读此分支'),
              ),
            ],
          );
        },
      ),
    ),
  );
}

final class _ArchivedWorkNotes extends StatefulWidget {
  const _ArchivedWorkNotes(this.revision, this.notes, this.chapter);
  final String revision;
  final List<BookStoryEntry> notes;
  final int chapter;

  @override
  State<_ArchivedWorkNotes> createState() => _ArchivedWorkNotesState();
}

final class _ArchivedWorkNotesState extends State<_ArchivedWorkNotes> {
  bool _showLater = false;

  @override
  Widget build(BuildContext context) {
    final hasLater = widget.notes.any(
      (note) => !note.visibleThrough(widget.chapter),
    );
    final notes = widget.notes.where(
      (note) => _showLater || note.visibleThrough(widget.chapter),
    );
    final review = reviewBookStory(
      notes.map((entry) => (entry: entry, revision: widget.revision)),
    );
    return AlertDialog(
      title: const Text('设定与提纲'),
      scrollable: true,
      content: SizedBox(
        width: 500,
        child: Column(
          children: [
            if (hasLater)
              SwitchListTile(
                title: const Text('显示后续生效的设定'),
                value: _showLater,
                onChanged: (value) => setState(() => _showLater = value),
              ),
            if (notes.isEmpty) const Text('当前范围暂无设定或提纲'),
            for (final note in notes)
              ListTile(
                title: Text(note.displayTitle),
                subtitle: Text(
                  [
                    [
                      if (note.perspective.isNotEmpty) note.perspective,
                      if (note.activeChapters case final range?)
                        storyChapterWindowLabel(note.kind, range),
                      if (note.retiredFrom case final first?) '第 $first 章起废止',
                      if (note.draftEvidence != null) '附正文选区证据',
                      if (note.locked) '已锁定',
                      review[note.id]!.label,
                    ].join(' · '),
                    note.content,
                  ].join('\n'),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}

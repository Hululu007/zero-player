part of 'book_chapter_version_dialog.dart';

extension _WorkStoryReasons on _WorkStoryState {
  bool _hasStoryReasons(BookWorkStoryNote note) =>
      note.entry.kind == BookStoryEntryKind.fact ||
      note.review.conflicting ||
      note.entry.dependencies.isNotEmpty ||
      widget.continuity != null && note.entry.draftEvidence != null;

  Future<void> _showStoryReasons(
    BookWorkStoryNote note, {
    BookWorkStoryNote? basis,
  }) async {
    final lookup = _lookup;
    final notes = _index?.notes ?? const <BookWorkStoryNote>[];
    if (!widget.allowed() || lookup == null) return;
    final continuity = widget.continuity;
    final citation = await showDialog<BookWorkStoryCitation>(
      context: context,
      builder: (_) => _versionAccess(
        widget.allowed,
        widget.accessChanges,
        _WorkStoryReasonDialog(
          note,
          notes,
          lookup,
          basis: basis,
          readEvidence: continuity == null
              ? null
              : (source, token) =>
                    _readStoryEvidence(source, continuity, token),
          showImpact: (source) => _reviewStoryImpact(source),
        ),
      ),
    );
    if (citation == null ||
        !mounted ||
        !widget.allowed() ||
        continuity == null) {
      return;
    }
    continuity.openEvidence(citation);
    Navigator.pop(context);
  }

  Future<_StoryEvidence> _readStoryEvidence(
    BookWorkStoryNote note,
    _WorkChapterContinuity continuity,
    CancellationToken token,
  ) async {
    try {
      final citation = await withLinkedCancellation(
        token,
        _lifetime,
        (active) => continuity.readEvidence(note, active),
      );
      return (citation: citation, error: null);
    } on FormatException catch (error) {
      return (citation: null, error: error.message);
    } on Exception {
      return (citation: null, error: '此版本暂无法显示正文证据');
    }
  }
}

typedef _StoryEvidence = ({BookWorkStoryCitation? citation, String? error});

final class _WorkStoryReasonDialog extends StatefulWidget {
  const _WorkStoryReasonDialog(
    this.root,
    this.notes,
    this.lookup, {
    required this.basis,
    required this.readEvidence,
    required this.showImpact,
  });

  final BookWorkStoryNote root;
  final List<BookWorkStoryNote> notes;
  final BookWorkStoryLookup lookup;
  final BookWorkStoryNote? basis;
  final Future<_StoryEvidence> Function(BookWorkStoryNote, CancellationToken)?
  readEvidence;
  final ValueChanged<BookWorkStoryNote> showImpact;

  @override
  State<_WorkStoryReasonDialog> createState() => _WorkStoryReasonState();
}

final class _WorkStoryReasonState extends State<_WorkStoryReasonDialog> {
  late final _path = [widget.root];
  BookWorkStoryNote get _note => _path.last;
  CancellationToken? _request;
  Future<_StoryEvidence>? _evidence;

  @override
  void initState() {
    super.initState();
    _loadEvidence();
  }

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  void _loadEvidence() {
    _request?.cancel();
    _evidence = null;
    if (widget.readEvidence case final read?
        when _note.entry.draftEvidence != null) {
      _evidence = read(_note, _request = CancellationToken());
    }
  }

  void _inspect(BookWorkStoryNote note) {
    final earlier = _path.indexWhere((item) => item.entry.id == note.entry.id);
    setState(() {
      if (earlier < 0) {
        _path.add(note);
      } else {
        _path.removeRange(earlier + 1, _path.length);
      }
      _loadEvidence();
    });
  }

  @override
  Widget build(BuildContext context) {
    final note = _note;
    final links = widget.lookup.trace(note).toList();
    return AlertDialog(
      title: const Text('衔接依据'),
      scrollable: true,
      content: SizedBox(
        width: 540,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${note.chapter.title} · ${note.entry.displayTitle}'),
            Text(note.review.label),
            Text(note.entry.content),
            if (widget.basis case final basis? when _path.length == 1)
              TextButton.icon(
                icon: const Icon(Icons.link),
                label: const Text('查看匹配依据'),
                onPressed: () => _inspect(basis),
              ),
            if (_evidence case final evidence?) _quote(evidence),
            if (note.review.conflicting)
              for (final other in widget.notes.where(
                (item) => storyFactsConflict(note.entry, item.entry),
              ))
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('可能冲突 · ${other.chapter.title}'),
                  subtitle: Text(
                    '${other.entry.displayTitle}\n${other.entry.content}',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _inspect(other),
                ),
            if (links.isNotEmpty) _relations(context, links),
          ],
        ),
      ),
      actions: [
        if (_path.length > 1)
          TextButton(
            onPressed: () => _inspect(_path[_path.length - 2]),
            child: const Text('返回上一条'),
          ),
        if (note.entry.kind == BookStoryEntryKind.fact)
          TextButton(
            onPressed: () => widget.showImpact(note),
            child: const Text('查看受影响章节'),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget _quote(Future<_StoryEvidence> evidence) =>
      FutureBuilder<_StoryEvidence>(
        future: evidence,
        builder: (context, result) {
          if (result.connectionState != ConnectionState.done) {
            return const LinearProgressIndicator();
          }
          if (result.data?.citation case final citation?) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(citation.anchor.quote),
                OutlinedButton.icon(
                  icon: const Icon(Icons.my_location_outlined),
                  label: const Text('定位正文证据'),
                  onPressed: () => Navigator.pop(context, citation),
                ),
              ],
            );
          }
          return Text(result.data?.error ?? '此版本暂无法显示正文证据');
        },
      );

  Widget _relations(BuildContext context, List<BookWorkStoryReference> links) =>
      SizedBox(
        height: (MediaQuery.sizeOf(context).height * .32).clamp(118.0, 300.0),
        child: ListView.builder(
          itemCount: links.length,
          itemBuilder: (_, position) => _reason(links[position]),
        ),
      );

  Widget _reason(BookWorkStoryReference link) {
    final source = link.source;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(link.owner.entry.displayTitle),
      subtitle: Text(
        [
          link.state.label,
          if (source != null) ...[
            '${source.chapter.title} · ${source.entry.displayTitle}',
            source.entry.content,
          ],
        ].join('\n'),
      ),
      trailing: source == null ? null : const Icon(Icons.chevron_right),
      onTap: source == null ? null : () => _inspect(source),
    );
  }
}

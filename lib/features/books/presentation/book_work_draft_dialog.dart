part of 'book_chapter_version_dialog.dart';

typedef _WorkDraftDecision = ({bool current, BookWorkDraftFactChanges facts});

Future<BookWorkBranch?> confirmBookWorkDraft(
  BuildContext context, {
  required BookChapterVariants variants,
  required LiveWorkEdition? edition,
  required VersionAnchor anchor,
  required String draft,
  required CancellationToken token,
  required bool Function() allowed,
  required Listenable accessChanges,
}) async {
  final review = edition == null
      ? await variants.reviewOriginalWorkDraft(
          anchor: anchor,
          draft: draft,
          token: token,
        )
      : await variants.reviewWorkDraft(
          branchId: edition.branch,
          edition: edition.revision,
          anchor: anchor,
          draft: draft,
          token: token,
        );
  if (!context.mounted || !allowed()) return null;
  final target = await showDialog<_WorkDraftDecision>(
    context: context,
    builder: (_) => _versionAccess(
      allowed,
      accessChanges,
      _WorkDraftDialog(
        review,
        draft.length,
        fromOriginal: edition == null,
        allowed: allowed,
        accessChanges: accessChanges,
      ),
    ),
  );
  if (target == null || !context.mounted || !allowed()) return null;
  final String? forkName;
  if (target.current) {
    forkName = null;
  } else {
    forkName = await chooseBookWorkBranchName(
      context,
      edition == null ? '命名全书分支' : '从此版本另存分支',
      allowed,
      accessChanges,
    );
    if (forkName == null || !context.mounted || !allowed()) return null;
  }
  if (edition == null) {
    if (forkName == null) return null;
    return variants.adoptOriginalWorkDraft(
      anchor: anchor,
      draft: draft,
      name: forkName,
      token: token,
      facts: target.facts,
    );
  }
  return variants.adoptWorkDraft(
    branchId: edition.branch,
    edition: edition.revision,
    anchor: anchor,
    draft: draft,
    token: token,
    forkName: forkName,
    facts: target.facts,
  );
}

enum _DraftText {
  original('原作底本'),
  current('所读版本'),
  draft('试写预览');

  const _DraftText(this.label);
  final String label;
}

final class _WorkDraftDialog extends StatefulWidget {
  const _WorkDraftDialog(
    this.review,
    this.replacementLength, {
    required this.fromOriginal,
    required this.allowed,
    required this.accessChanges,
  });
  final BookWorkDraftReview review;
  final int replacementLength;
  final bool fromOriginal;
  final bool Function() allowed;
  final Listenable accessChanges;

  @override
  State<_WorkDraftDialog> createState() => _WorkDraftDialogState();
}

final class _WorkDraftDialogState extends State<_WorkDraftDialog> {
  _DraftText _view = _DraftText.draft;
  BookWorkDraftFactChanges _facts = const BookWorkDraftFactChanges();

  Future<void> _reviewFacts() async {
    final result = await showDialog<BookWorkDraftFactChanges>(
      context: context,
      builder: (_) => _versionAccess(
        widget.allowed,
        widget.accessChanges,
        _WorkDraftFactsDialog(
          widget.review.facts,
          _facts,
          widget.allowed,
          widget.accessChanges,
        ),
      ),
    );
    if (mounted && result != null && widget.allowed()) {
      setState(() => _facts = result);
    }
  }

  void _adopt(bool current) =>
      Navigator.pop(context, (current: current, facts: _facts));

  Widget _text(BuildContext context) {
    final review = widget.review;
    if (_view == _DraftText.original) return SelectableText(review.original);
    final isDraft = _view == _DraftText.draft;
    final text = isDraft ? review.draft : review.current;
    final from = review.start;
    final until = isDraft ? from + widget.replacementLength : review.end;
    final colors = Theme.of(context).colorScheme;
    return SelectableText.rich(
      TextSpan(
        children: [
          TextSpan(text: text.substring(0, from)),
          TextSpan(
            text: text.substring(from, until),
            style: TextStyle(
              color: colors.onTertiaryContainer,
              backgroundColor: colors.tertiaryContainer,
            ),
          ),
          TextSpan(text: text.substring(until)),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('对照并采用试写'),
    scrollable: true,
    content: SizedBox(
      width: 620,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final tab in _DraftText.values)
                if (!widget.fromOriginal || tab != _DraftText.current)
                  ChoiceChip(
                    label: Text(tab.label),
                    selected: tab == _view,
                    onSelected: (_) => setState(() => _view = tab),
                  ),
            ],
          ),
          if (!widget.fromOriginal && !widget.review.canAdoptCurrent)
            const Text('从此版本另存分支，或打开分支的最新版本继续。'),
          if (widget.review.hasStory) const Text('本章引用的设定及其依赖在采用后需要重新核对。'),
          TextButton(onPressed: _reviewFacts, child: const Text('核对设定变更')),
          if (!_facts.isEmpty)
            Text('新增 ${_facts.added.length} 条 · 废止 ${_facts.retired.length} 条'),
          if (widget.review.facts.review(_facts).any(_draftFactHasConflict))
            const Text('新增设定有可能冲突或需要区分同名。采用后可继续核对。'),
          const SizedBox(height: 12),
          _text(context),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      if (widget.fromOriginal)
        FilledButton(
          onPressed: () => _adopt(false),
          child: const Text('创建全书分支'),
        )
      else ...[
        TextButton(onPressed: () => _adopt(false), child: const Text('另存为新分支')),
        if (widget.review.canAdoptCurrent)
          FilledButton(
            onPressed: () => _adopt(true),
            child: const Text('采用到当前分支'),
          ),
      ],
    ],
  );
}

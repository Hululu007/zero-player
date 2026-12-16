part of 'book_chapter_version_dialog.dart';

typedef _WorkDraftDecision = ({
  bool current,
  String? name,
  bool configure,
  BookWorkDraftFactChanges facts,
});

Future<BookWorkBranch?> confirmBookWorkDraft(
  BuildContext context, {
  required BookChapterVariants variants,
  required LiveWorkEdition? edition,
  required VersionAnchor anchor,
  required String draft,
  required CancellationToken token,
  required bool Function() allowed,
  required Listenable accessChanges,
  String? reason,
  VoidCallback? configureReading,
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
  String? suggested;
  if (edition == null) {
    final names = (await variants.workBranches(
      token,
      includeArchived: true,
    )).map((branch) => branch.name).toSet();
    final base = '第${review.facts.chapterNumber}章 · 新走向';
    suggested = base;
    for (var suffix = 2; names.contains(suggested); suffix++) {
      suggested = '$base $suffix';
    }
  }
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
        suggested: suggested,
        reason: reason,
        canConfigure:
            configureReading != null &&
            review.facts.chapterNumber < review.facts.chapterCount,
        allowed: allowed,
        accessChanges: accessChanges,
      ),
    ),
  );
  if (target == null || !context.mounted || !allowed()) return null;
  final String? forkName;
  if (target.name != null) {
    forkName = target.name;
  } else if (target.current) {
    forkName = null;
  } else {
    forkName = await chooseBookWorkBranchName(
      context,
      '从此版本另存分支',
      allowed,
      accessChanges,
    );
    if (forkName == null || !context.mounted || !allowed()) return null;
  }
  final BookWorkBranch updated;
  if (edition == null) {
    if (forkName == null) return null;
    updated = await variants.adoptOriginalWorkDraft(
      anchor: anchor,
      draft: draft,
      name: forkName,
      token: token,
      facts: target.facts,
    );
  } else {
    updated = await variants.adoptWorkDraft(
      branchId: edition.branch,
      edition: edition.revision,
      anchor: anchor,
      draft: draft,
      token: token,
      forkName: forkName,
      facts: target.facts,
    );
  }
  if (target.configure) configureReading?.call();
  return updated;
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
    required this.suggested,
    required this.canConfigure,
    this.reason,
    required this.allowed,
    required this.accessChanges,
  });
  final BookWorkDraftReview review;
  final int replacementLength;
  final bool fromOriginal;
  final String? suggested, reason;
  final bool canConfigure;
  final bool Function() allowed;
  final Listenable accessChanges;

  @override
  State<_WorkDraftDialog> createState() => _WorkDraftDialogState();
}

final class _WorkDraftDialogState extends State<_WorkDraftDialog> {
  _DraftText _view = _DraftText.draft;
  late final _name = TextEditingController(text: widget.suggested);
  bool _configure = false;
  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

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

  void _adopt(bool current) => Navigator.pop(context, (
    current: current,
    facts: _facts,
    configure: _configure,
    name: widget.fromOriginal ? _name.text.trim() : null,
  ));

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
    constraints: const BoxConstraints(maxWidth: 1024),
    insetPadding: const EdgeInsets.all(12),
    title: Text(widget.reason == null ? '对照并采用试写' : '对照随读修正'),
    scrollable: true,
    content: SizedBox(
      width: 960,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.fromOriginal)
            TextField(
              controller: _name,
              decoration: const InputDecoration(
                labelText: '全书分支名称',
                helperText: '原作会保留，之后可以继续在这条分支上改写。',
              ),
              maxLength: 80,
              onChanged: (_) => setState(() {}),
            ),
          if (widget.reason case final reason?) ...[
            Text(reason, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            _ComparisonExcerpt(
              label: '所读版本',
              text: widget.review.current.substring(
                widget.review.start,
                widget.review.end,
              ),
            ),
            _ComparisonExcerpt(
              label: '建议修改',
              text: widget.review.draft.substring(
                widget.review.start,
                widget.review.start + widget.replacementLength,
              ),
            ),
          ],
          if (widget.canConfigure)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('采用后设置随读修正'),
              subtitle: const Text('读到冲突时，让 AI 只改相关句子。开启前会确认发送范围。'),
              value: _configure,
              onChanged: (value) => setState(() => _configure = value ?? false),
            ),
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
          DefaultTextStyle.merge(
            style: const TextStyle(height: 1.65),
            child: _text(context),
          ),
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
          onPressed: _name.text.trim().isEmpty ? null : () => _adopt(false),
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

final class _ComparisonExcerpt extends StatelessWidget {
  const _ComparisonExcerpt({required this.label, required this.text});
  final String label, text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
          SelectableText(
            text,
            style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
          ),
        ],
      ),
    );
  }
}

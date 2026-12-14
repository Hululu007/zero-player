import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_summary_overview.dart';
import '../application/book_summary_synthesis.dart';
import '../domain/book.dart';

typedef RunBookSummaryOverview =
    Future<void> Function(
      BookSummaryScope scope,
      CancellationToken token,
      ValueChanged<BookSummaryChapterResult> onChapter,
    );
typedef BookSummaryDestination = ({
  BookChapter chapter,
  BookSummaryCitation? citation,
});
typedef ValidateSummaryCitation =
    Future<void> Function(
      BookChapter chapter,
      BookSummaryCitation citation,
      CancellationToken token,
    );
typedef RunBookSummarySynthesis =
    Future<BookSummarySectionPoint?> Function(
      BookSummaryVolumeGroup group,
      CancellationToken token,
    );

Future<BookSummaryDestination?> showBookSummaryOverview(
  BuildContext context, {
  required BookSummaryOverviewPlan plan,
  required String providerLabel,
  required RunBookSummaryOverview run,
  required ValidateSummaryCitation validateCitation,
  required bool Function() allowed,
  required Listenable changes,
  String? editionLabel,
  RunBookSummarySynthesis? synthesize,
}) => showDialog<BookSummaryDestination>(
  context: context,
  builder: (_) => _SummaryOverviewDialog(
    plan: plan,
    providerLabel: providerLabel,
    editionLabel: editionLabel,
    run: run,
    validateCitation: validateCitation,
    allowed: allowed,
    changes: changes,
    synthesize: synthesize,
  ),
);

enum _SummaryRange { current, read, whole }

enum _SummaryView { chapters, sections, gaps }

final class _SummaryOverviewDialog extends StatefulWidget {
  const _SummaryOverviewDialog({
    required this.plan,
    required this.providerLabel,
    required this.editionLabel,
    required this.run,
    required this.validateCitation,
    required this.allowed,
    required this.changes,
    required this.synthesize,
  });
  final BookSummaryOverviewPlan plan;
  final String providerLabel;
  final String? editionLabel;
  final RunBookSummaryOverview run;
  final ValidateSummaryCitation validateCitation;
  final bool Function() allowed;
  final Listenable changes;
  final RunBookSummarySynthesis? synthesize;

  @override
  State<_SummaryOverviewDialog> createState() => _SummaryOverviewState();
}

final class _SummaryOverviewState extends State<_SummaryOverviewDialog>
    with WidgetsBindingObserver {
  final _chapters = <int, BookSummaryChapterResult>{};
  final _rejected = <int>{};
  final _scroll = ScrollController();
  late final _cutoff = TextEditingController(
    text: '${widget.plan.current + 1}',
  );
  late BookSummaryScope? _scope = widget.plan.scope(widget.plan.current + 1);
  _SummaryRange _range = _SummaryRange.current;
  _SummaryView _view = _SummaryView.chapters;
  BookSummarySection? _section;
  List<BookSummarySectionPoint> _points = const [];
  final _synthesisTrail = <BookSummaryVolumeGroup>[];
  CancellationToken? _work;
  CancellationToken? _citation;
  String? _notice;

  int get _available => (_scope?.chapters.length ?? 0) - _rejected.length;
  bool get _busy => _work != null || _citation != null;

  @override
  void initState() {
    super.initState();
    widget.changes.addListener(_checkAccess);
    WidgetsBinding.instance.addObserver(this);
    _checkAccess();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _work?.cancel();
      _citation?.cancel();
    }
  }

  void _checkAccess() {
    if (widget.allowed()) return;
    _work?.cancel();
    _citation?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _choose(_SummaryRange range) {
    if (_busy) return;
    final through = switch (range) {
      _SummaryRange.current => widget.plan.current + 1,
      _SummaryRange.whole => widget.plan.total,
      _SummaryRange.read => int.tryParse(_cutoff.text),
    };
    if (_range == range && _scope?.through == through) return;
    setState(() {
      _range = range;
      _scope = through != null && through > 0 && through <= widget.plan.total
          ? widget.plan.scope(through)
          : null;
      _view = _SummaryView.chapters;
      _clearResults();
    });
  }

  void _clearResults() {
    _chapters.clear();
    _rejected.clear();
    _section = null;
    _points = const [];
    _synthesisTrail.clear();
    _notice = null;
  }

  Future<void> _run() async {
    final scope = _scope;
    if (!widget.allowed() || _busy || scope == null || _available == 0) return;
    final token = CancellationToken();
    setState(() {
      _work = token;
      _view = _SummaryView.chapters;
      _clearResults();
    });
    try {
      await widget.run(scope, token, (chapter) {
        token.check();
        if (!mounted || !widget.allowed()) throw const RequestCancelled();
        setState(() {
          if (chapter.points.isEmpty) {
            _rejected.add(chapter.number);
          } else {
            _chapters[chapter.number] = chapter;
          }
        });
      });
    } on RequestCancelled {
      _feedback('已暂停，重新开始会读取已完成的摘要');
    } on FormatException catch (error) {
      _feedback(error.message);
    } on Exception {
      _feedback('提要暂未完成，可重试');
    } finally {
      if (mounted) setState(() => _work = null);
    }
  }

  Future<void> _openCitation(BookSummarySectionPoint item) async {
    if (_busy || !widget.allowed()) return;
    final token = CancellationToken();
    setState(() => _citation = token);
    final chapter = item.chapter.chapter;
    final citation = item.point.citation;
    try {
      await widget.validateCitation(chapter, citation, token);
      token.check();
      if (!mounted || !widget.allowed()) return;
      Navigator.pop(context, (chapter: chapter, citation: citation));
    } on RequestCancelled {
      return;
    } on Exception {
      if (mounted && widget.allowed()) {
        setState(() {
          _chapters.remove(item.chapter.number);
          _notice = '摘要出处已变化，请重新打开整书提要后生成';
        });
      }
    } finally {
      if (mounted) setState(() => _citation = null);
    }
  }

  void _feedback(String message) {
    if (mounted && widget.allowed()) setState(() => _notice = message);
  }

  void _chooseSynthesis(
    BookSummaryScope scope,
    Iterable<BookSummarySection> sections,
  ) {
    if (_busy || !widget.allowed()) return;
    final windows = BookSummarySynthesis.forSections(
      sections,
      scope.chapters,
      _chapters,
      _rejected,
    );
    final group = BookSummaryVolumeGroup.plan(windows);
    if (group.segment != null) {
      unawaited(_openSynthesis(group));
    } else {
      _openSynthesisGroup(group);
    }
  }

  void _openSynthesisGroup(BookSummaryVolumeGroup group) {
    _scroll.jumpTo(0);
    setState(() {
      _synthesisTrail.add(group);
      _notice = null;
    });
  }

  Future<void> _openSynthesis(BookSummaryVolumeGroup group) async {
    final synthesize = widget.synthesize;
    if (synthesize == null ||
        _busy ||
        !widget.allowed() ||
        !group.hasMaterial) {
      return;
    }
    final token = CancellationToken();
    setState(() {
      _citation = token;
      _notice = null;
    });
    try {
      final point = await synthesize(group, token);
      token.check();
      if (point == null || !mounted || !widget.allowed()) return;
      Navigator.pop(context, (
        chapter: point.chapter.chapter,
        citation: point.point.citation,
      ));
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      _feedback(error.message);
    } on Exception {
      _feedback(group.segment == null ? '暂时无法准备跨段归并' : '暂时无法打开模型分卷提要');
    } finally {
      if (mounted) setState(() => _citation = null);
    }
  }

  @override
  void dispose() {
    widget.changes.removeListener(_checkAccess);
    WidgetsBinding.instance.removeObserver(this);
    _work?.cancel();
    _citation?.cancel();
    _cutoff.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.allowed()) return const SizedBox.shrink();
    final scope = _scope;
    return AlertDialog(
      title: const Text('整书提要'),
      content: SizedBox(
        width: 530,
        height: math.min(475, MediaQuery.sizeOf(context).height * .58),
        child: CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverToBoxAdapter(child: _controls(scope)),
            if (scope != null) _results(scope),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _work != null
              ? _work!.cancel
              : () => Navigator.pop(context),
          child: Text(_work != null ? '暂停' : '关闭'),
        ),
        FilledButton(
          onPressed: _busy || _available == 0 || _chapters.length == _available
              ? null
              : _run,
          child: const Text('总结可处理章节'),
        ),
      ],
    );
  }

  Widget _controls(BookSummaryScope? scope) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (widget.editionLabel case final edition?) Text(edition),
      Text(widget.providerLabel),
      Wrap(
        spacing: 6,
        children: [
          _rangeChip(_SummaryRange.current, '到当前章'),
          _rangeChip(_SummaryRange.read, '已读范围'),
          _rangeChip(_SummaryRange.whole, '整本书'),
        ],
      ),
      if (_range == _SummaryRange.read)
        TextField(
          controller: _cutoff,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            labelText: '最后读完的章号',
            hintText: '1–${widget.plan.total}',
            errorText: scope == null ? '请输入有效章号' : null,
          ),
          onChanged: (_) => _choose(_SummaryRange.read),
        ),
      if (_range == _SummaryRange.whole) const Text('整本提要可能包含尚未读到的情节。'),
      if (scope != null) ..._coverage(scope),
      if (_busy) const LinearProgressIndicator(),
      if (_notice case final notice?) Text(notice),
    ],
  );

  Widget _rangeChip(_SummaryRange range, String label) => ChoiceChip(
    label: Text(label),
    selected: _range == range,
    onSelected: _busy ? null : (_) => _choose(range),
  );

  List<Widget> _coverage(BookSummaryScope scope) {
    final missing = scope.through - _available;
    final percent = (_chapters.length * 100 / scope.through).floor();
    return [
      Text('$_available / ${scope.through} 章可处理'),
      Text('已完成 ${_chapters.length} / $_available 章'),
      Text('覆盖 ${_chapters.length} / ${scope.through} 章（$percent%）'),
      Wrap(
        spacing: 4,
        children: [
          _viewButton(_SummaryView.chapters, '逐章摘要'),
          _viewButton(_SummaryView.sections, '分卷提要'),
          if (missing > 0) _viewButton(_SummaryView.gaps, '缺章明细（$missing）'),
        ],
      ),
    ];
  }

  Widget _viewButton(_SummaryView view, String label) => TextButton(
    onPressed: _busy || _view == view && _section == null
        ? null
        : () {
            _scroll.jumpTo(0);
            setState(() {
              _view = view;
              _section = null;
              _points = const [];
              _synthesisTrail.clear();
              _notice = null;
            });
          },
    child: Text(label),
  );

  Widget _results(BookSummaryScope scope) => switch (_view) {
    _SummaryView.chapters => SliverList(
      delegate: SliverChildBuilderDelegate(
        (_, index) => _chapterTile(_chapters.values.elementAt(index)),
        childCount: _chapters.length,
      ),
    ),
    _SummaryView.gaps => _gaps(scope),
    _SummaryView.sections => _sections(scope),
  };

  Widget _gaps(BookSummaryScope scope) {
    final gaps = scope.gaps(_rejected);
    return SliverList(
      delegate: SliverChildBuilderDelegate((_, index) {
        final gap = gaps[index];
        return ListTile(
          dense: true,
          title: Text(bookSummaryRange(gap.first, gap.last)),
          subtitle: const Text('缺少可核对的离线正文'),
        );
      }, childCount: gaps.length),
    );
  }

  Widget _sections(BookSummaryScope scope) {
    if (_synthesisTrail.lastOrNull case final group?) {
      return _synthesisChoices(group);
    }
    if (_section case final selected?) {
      return SliverList(
        delegate: SliverChildListDelegate([
          _sectionHeading(selected),
          if (widget.synthesize != null)
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                onPressed: _busy || _covered(selected) == 0
                    ? null
                    : () => _chooseSynthesis(scope, [selected]),
                child: const Text('模型综合提要'),
              ),
            ),
          for (final point in _points) _pointTile(point),
        ]),
      );
    }
    final canGroup = widget.synthesize != null && scope.sections.length > 1;
    return SliverList(
      delegate: SliverChildBuilderDelegate(
        (_, index) => canGroup && index == 0
            ? Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton(
                  onPressed: _busy || _chapters.isEmpty
                      ? null
                      : () => _chooseSynthesis(scope, scope.sections),
                  child: const Text('综合所选范围'),
                ),
              )
            : _sectionTile(scope.sections[index - (canGroup ? 1 : 0)]),
        childCount: scope.sections.length + (canGroup ? 1 : 0),
      ),
    );
  }

  Widget _synthesisChoices(BookSummaryVolumeGroup group) => SliverList(
    delegate: SliverChildBuilderDelegate((_, index) {
      if (index == 0) return _synthesisGroupActions(group);
      final child = group.children[index - 1];
      final segment = child.segment;
      return ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(
          segment == null
              ? '打开 ${child.section.range}'
              : '综合 ${child.section.range}',
        ),
        subtitle: Text(segment?.coverage ?? '${child.children.length} 个子范围'),
        onTap: _busy || !child.hasMaterial
            ? null
            : segment == null
            ? () => _openSynthesisGroup(child)
            : () => _openSynthesis(child),
      );
    }, childCount: group.children.length + 1),
  );

  Widget _synthesisGroupActions(BookSummaryVolumeGroup group) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _sectionHeading(group.section),
      Wrap(
        spacing: 8,
        children: [
          TextButton(
            onPressed: _busy
                ? null
                : () {
                    _scroll.jumpTo(0);
                    setState(() {
                      _synthesisTrail.removeLast();
                      _notice = null;
                    });
                  },
            child: Text(
              _synthesisTrail.length > 1
                  ? '返回上级范围'
                  : _section == null
                  ? '返回分卷列表'
                  : '返回本卷提要',
            ),
          ),
          OutlinedButton(
            onPressed: _busy || !group.hasMaterial
                ? null
                : () => _openSynthesis(group),
            child: const Text('归并此范围'),
          ),
        ],
      ),
    ],
  );

  int _covered(BookSummarySection section) {
    var total = 0;
    for (var number = section.first; number <= section.last; number++) {
      if (_chapters.containsKey(number)) total++;
    }
    return total;
  }

  Widget _sectionTile(BookSummarySection section) {
    final covered = _covered(section);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(section.volume.isEmpty ? section.range : section.volume),
      subtitle: Text(
        '${section.volume.isEmpty ? '' : '${section.range} · '}覆盖 $covered / ${section.count} 章',
      ),
      trailing: const Icon(Icons.chevron_right),
      enabled: covered != 0,
      onTap: covered == 0
          ? null
          : () {
              _scroll.jumpTo(0);
              setState(() {
                _section = section;
                _points = section.summarize(_chapters);
              });
            },
    );
  }

  Widget _sectionHeading(BookSummarySection section) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(section.volume.isEmpty ? section.range : section.volume),
    subtitle: Text(
      '${section.range} · 覆盖 ${_covered(section)} / ${section.count} 章',
    ),
  );

  Widget _pointTile(BookSummarySectionPoint item) {
    final number = item.chapter.number;
    final current = _chapters.containsKey(number);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(current ? item.point.text : '第 $number 章出处已变化'),
      subtitle: current
          ? Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _busy ? null : () => _openCitation(item),
                child: Text('查看第 $number 章原文'),
              ),
            )
          : null,
    );
  }

  Widget _chapterTile(BookSummaryChapterResult result) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(result.chapter.title),
    subtitle: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          result.points.first.text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        TextButton(
          onPressed: _busy
              ? null
              : () => Navigator.pop(context, (
                  chapter: result.chapter,
                  citation: null,
                )),
          child: Text('查看本章 ${result.blocks} 段摘要'),
        ),
      ],
    ),
  );
}

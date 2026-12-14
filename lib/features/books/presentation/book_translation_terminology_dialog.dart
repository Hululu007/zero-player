import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_chapter_translation.dart';
import '../application/book_translation_terminology_review.dart';
import '../domain/book.dart';

Future<void> showBookTerminologyReview(
  BuildContext context, {
  required List<BookChapter> chapters,
  required BookTerminologyReview review,
  required bool Function() allowed,
  required Listenable changes,
  required CancellationToken token,
  required Future<BookTranslationBlock> Function(BookTerminologyFinding)
  readFinding,
}) => showDialog<void>(
  context: context,
  builder: (_) => _TerminologyDialog(
    chapters: chapters,
    review: review,
    allowed: allowed,
    changes: changes,
    token: token,
    readFinding: readFinding,
  ),
);

final class _TerminologyDialog extends StatefulWidget {
  const _TerminologyDialog({
    required this.chapters,
    required this.review,
    required this.allowed,
    required this.changes,
    required this.token,
    required this.readFinding,
  });

  final List<BookChapter> chapters;
  final BookTerminologyReview review;
  final bool Function() allowed;
  final Listenable changes;
  final CancellationToken token;
  final Future<BookTranslationBlock> Function(BookTerminologyFinding)
  readFinding;

  @override
  State<_TerminologyDialog> createState() => _TerminologyDialogState();
}

final class _TerminologyDialogState extends State<_TerminologyDialog> {
  BookTerminologyFinding? _finding;
  BookTranslationBlock? _block;
  String? _message;
  var _closing = false;
  late final void Function() _detachToken;

  bool get _allowed => !widget.token.isCancelled && widget.allowed();

  @override
  void initState() {
    super.initState();
    widget.changes.addListener(_checkAccess);
    _detachToken = widget.token.listen(_checkAccess);
    _checkAccess();
  }

  void _checkAccess() {
    if (_allowed || _closing) return;
    _closing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _detachToken();
    widget.changes.removeListener(_checkAccess);
    super.dispose();
  }

  Future<void> _open(BookTerminologyFinding finding) async {
    if (!_allowed || _finding != null) return;
    setState(() => _finding = finding);
    try {
      final block = await widget.readFinding(finding);
      if (mounted && _allowed && _finding == finding) {
        setState(() => _block = block);
      }
    } on RequestCancelled {
      _feedback(finding, '读取已暂停');
    } on FormatException catch (error) {
      _feedback(finding, error.message);
    } on Exception {
      _feedback(finding, '暂时无法读取此段');
    }
  }

  void _feedback(BookTerminologyFinding finding, String message) {
    if (mounted && _allowed && _finding == finding) {
      setState(() => _message = message);
    }
  }

  void _back() => setState(() {
    _finding = null;
    _block = null;
    _message = null;
  });

  @override
  Widget build(BuildContext context) {
    if (!_allowed || _closing) return const SizedBox.shrink();
    final finding = _finding;
    return AlertDialog(
      title: Text(
        finding == null ? '术语复核' : widget.chapters[finding.chapterIndex].title,
      ),
      content: SizedBox(
        width: 520,
        height: (MediaQuery.sizeOf(context).height * .49).clamp(130, 430),
        child: finding == null ? _results() : _detail(finding),
      ),
      actions: [
        if (finding != null)
          TextButton(onPressed: _back, child: const Text('返回复核结果')),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
      ],
    );
  }

  Widget _results() {
    final review = widget.review;
    return ListView.builder(
      key: const PageStorageKey('terminology-results'),
      itemCount: review.findings.length + 1,
      itemBuilder: (_, index) {
        if (index == 0) {
          final result = switch (review) {
            BookTerminologyReview(terms: 0) => '此任务的术语表没有适用于目标语言的条目。',
            BookTerminologyReview(matchedTerms: 0) => '已完成段落的原文未命中任务术语。',
            BookTerminologyReview(findings: []) => '已命中的术语均包含预期译名。',
            _ => '${review.findings.length} 段缺少预期译名，请打开原译核对。',
          };
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '已复核 ${review.chapters} / ${review.totalChapters} 章，'
                '${review.blocks} 段，命中 ${review.matchedTerms} / ${review.terms} 项术语。',
              ),
              Text(result),
              const Text('按冻结术语表逐段比对文字，译法以人工核对为准。'),
            ],
          );
        }
        final finding = review.findings[index - 1];
        return ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(widget.chapters[finding.chapterIndex].title),
          subtitle: Text(
            '第 ${finding.blockIndex + 1} 段 · '
            '${finding.terms.map((term) => term.source).join('、')}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => _open(finding),
        );
      },
    );
  }

  Widget _detail(BookTerminologyFinding finding) {
    final block = _block;
    final message = _message;
    return ListView(
      key: ValueKey(finding),
      children: [
        Text('第 ${finding.blockIndex + 1} 段'),
        if (message != null)
          Text(message)
        else if (block == null)
          const LinearProgressIndicator()
        else ...[
          for (final term in finding.terms)
            Text(
              '${term.source} → ${term.translation}${term.locked ? '（锁定）' : ''}',
            ),
          const Divider(),
          const Text('原文'),
          SelectableText(block.original.quote),
          const Divider(),
          const Text('已保存译文'),
          SelectableText(block.translated),
        ],
      ],
    );
  }
}

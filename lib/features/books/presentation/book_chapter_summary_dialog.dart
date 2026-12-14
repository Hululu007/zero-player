import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../domain/book_assistant.dart';
import '../domain/book_text_version.dart';

typedef RunBookChapterSummary =
    Future<void> Function(
      CancellationToken token,
      bool cacheOnly,
      ValueChanged<BookAssistantResult> onResult,
    );

Future<VersionAnchor?> showBookChapterSummary(
  BuildContext context, {
  required String chapter,
  required String version,
  required int blocks,
  required String providerLabel,
  required RunBookChapterSummary run,
  required bool Function() allowed,
  required Listenable changes,
  String? editionLabel,
  bool showSaved = false,
}) => showDialog<VersionAnchor>(
  context: context,
  builder: (_) => _ChapterSummaryDialog(
    chapter,
    version,
    blocks,
    providerLabel,
    run,
    allowed,
    changes,
    showSaved,
    editionLabel,
  ),
);

final class _ChapterSummaryDialog extends StatefulWidget {
  const _ChapterSummaryDialog(
    this.chapter,
    this.version,
    this.blocks,
    this.providerLabel,
    this.run,
    this.allowed,
    this.changes,
    this.showSaved,
    this.editionLabel,
  );

  final String chapter, version, providerLabel;
  final String? editionLabel;
  final int blocks;
  final RunBookChapterSummary run;
  final bool Function() allowed;
  final Listenable changes;
  final bool showSaved;

  @override
  State<_ChapterSummaryDialog> createState() => _ChapterSummaryState();
}

final class _ChapterSummaryState extends State<_ChapterSummaryDialog>
    with WidgetsBindingObserver {
  final _summaries = <BookAssistantResult>[];
  CancellationToken? _work;
  String? _notice;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.changes.addListener(_access);
    _access();
    if (widget.showSaved) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _start(cacheOnly: true);
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _work?.cancel();
  }

  void _access() {
    if (widget.allowed()) return;
    _work?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _start({bool cacheOnly = false}) async {
    if (!widget.allowed() || _work != null) return;
    final token = CancellationToken();
    setState(() {
      _work = token;
      _notice = null;
      _summaries.clear();
    });
    try {
      await widget.run(token, cacheOnly, (summary) {
        token.check();
        if (!mounted || !widget.allowed()) throw const RequestCancelled();
        setState(() => _summaries.add(summary));
      });
      token.check();
    } on RequestCancelled {
      if (mounted && widget.allowed()) setState(() => _notice = '摘要已暂停，可继续生成');
    } on FormatException catch (error) {
      if (mounted && widget.allowed()) setState(() => _notice = error.message);
    } on Exception {
      if (mounted && widget.allowed()) setState(() => _notice = '摘要暂未完成，可重试');
    } finally {
      if (mounted) setState(() => _work = null);
    }
  }

  @override
  void dispose() {
    widget.changes.removeListener(_access);
    WidgetsBinding.instance.removeObserver(this);
    _work?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.allowed()) return const SizedBox.shrink();
    final running = _work != null;
    return AlertDialog(
      title: const Text('本章摘要'),
      content: SizedBox(
        width: 540,
        height: math.min(420, MediaQuery.sizeOf(context).height * .50),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${widget.chapter} · 显示版本 ${widget.version.substring(0, 8)}'),
            if (widget.editionLabel case final edition?) Text(edition),
            Text(widget.providerLabel),
            Text('${_summaries.length} / ${widget.blocks} 段'),
            if (running) const LinearProgressIndicator(),
            if (_notice case final notice?) Text(notice),
            Expanded(
              child: ListView.builder(
                itemCount: _summaries.length,
                itemBuilder: (context, index) =>
                    _result(_summaries[index], running),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: running ? _work!.cancel : () => Navigator.pop(context),
          child: Text(running ? '暂停' : '关闭'),
        ),
        FilledButton(
          onPressed: running || _summaries.length == widget.blocks
              ? null
              : _start,
          child: Text(_summaries.isEmpty ? '开始总结' : '继续总结'),
        ),
      ],
    );
  }

  Widget _result(BookAssistantResult summary, bool running) => ListTile(
    title: SelectableText(summary.text),
    subtitle: summary.citation == null
        ? null
        : Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: running
                  ? null
                  : () => Navigator.pop(context, summary.citation),
              child: const Text('查看原文出处'),
            ),
          ),
  );
}

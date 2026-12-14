import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_chapter_translation.dart';
import '../application/book_configured_chapter_translation.dart';
import '../application/book_reading_assistant.dart';
import '../application/book_whole_translation.dart';
import '../domain/book_assistant.dart';
import 'book_bilingual_paragraph.dart';
import 'book_online_translation_fields.dart';

typedef ReadAlignedSpeech =
    Future<void> Function(
      BuildContext,
      BookTranslationProgress,
      List<BookTranslationBlock>,
    );
typedef AdoptAlignedTranslation =
    Future<void> Function(
      String,
      List<BookTranslationBlock>,
      CancellationToken,
    );
typedef RunChapterTranslation =
    Future<bool?> Function(
      BuildContext,
      BookTranslationLanguages,
      CancellationToken,
      ValueChanged<BookTranslationProgress>,
    );
typedef OpenAdoptedChapter =
    Future<void> Function(BuildContext, CancellationToken);
typedef CompletedTranslationView = ({
  SavedTranslatedChapter result,
  Future<OpenAdoptedChapter> Function(CancellationToken) adopt,
});
typedef ViewCompletedTranslation =
    Future<CompletedTranslationView?> Function(
      BuildContext,
      BookTranslationLanguages,
      CancellationToken,
    );

Future<void> showBookChapterTranslation(
  BuildContext context, {
  required String scopeTitle,
  required int chapterCount,
  required String provider,
  required Future<BookAssistantUsage> Function() usage,
  required BookAssistantBudget limitCeiling,
  required Future<void> Function(BookAssistantBudget) setLimits,
  required Future<BookTranslationEstimate> Function(
    BookTranslationLanguages,
    CancellationToken,
  )
  estimate,
  required Listenable accessChanges,
  required bool Function() allowed,
  String initialLanguage = '简体中文',
  bool lockLanguage = false,
  bool configured = false,
  bool online = false,
  String? initialSourceLanguage,
  ReadAlignedSpeech? readAloud,
  AdoptAlignedTranslation? adopt,
  ViewCompletedTranslation? viewCompleted,
  Future<void> Function(
    BuildContext,
    BookTranslationLanguages,
    CancellationToken,
  )?
  reviewTerms,
  Future<bool> Function(BuildContext, BookTranslationLanguages)?
  editDependencies,
  required RunChapterTranslation run,
}) => showDialog<void>(
  context: context,
  builder: (_) => _ChapterTranslationDialog(
    scopeTitle: scopeTitle,
    chapterCount: chapterCount,
    provider: provider,
    initialLanguage: initialLanguage,
    lockLanguage: lockLanguage,
    configured: configured,
    online: online,
    initialSourceLanguage: initialSourceLanguage,
    usage: usage,
    limitCeiling: limitCeiling,
    setLimits: setLimits,
    estimate: estimate,
    accessChanges: accessChanges,
    allowed: allowed,
    run: run,
    readAloud: readAloud,
    adopt: adopt,
    viewCompleted: viewCompleted,
    reviewTerms: reviewTerms,
    editDependencies: editDependencies,
  ),
);

final class _ChapterTranslationDialog extends StatefulWidget {
  const _ChapterTranslationDialog({
    required this.scopeTitle,
    required this.chapterCount,
    required this.provider,
    required this.initialLanguage,
    required this.lockLanguage,
    required this.configured,
    required this.online,
    this.initialSourceLanguage,
    required this.usage,
    required this.limitCeiling,
    required this.setLimits,
    required this.estimate,
    required this.accessChanges,
    required this.allowed,
    required this.run,
    this.readAloud,
    this.adopt,
    this.viewCompleted,
    this.reviewTerms,
    this.editDependencies,
  });

  final String scopeTitle, provider, initialLanguage;
  final bool lockLanguage, configured, online;
  final String? initialSourceLanguage;
  final Future<BookAssistantUsage> Function() usage;
  final BookAssistantBudget limitCeiling;
  final Future<void> Function(BookAssistantBudget) setLimits;
  final Future<BookTranslationEstimate> Function(
    BookTranslationLanguages,
    CancellationToken,
  )
  estimate;
  final int chapterCount;
  final Listenable accessChanges;
  final bool Function() allowed;
  final ReadAlignedSpeech? readAloud;
  final AdoptAlignedTranslation? adopt;
  final ViewCompletedTranslation? viewCompleted;
  final Future<void> Function(
    BuildContext,
    BookTranslationLanguages,
    CancellationToken,
  )?
  reviewTerms;
  final Future<bool> Function(BuildContext, BookTranslationLanguages)?
  editDependencies;
  final RunChapterTranslation run;

  @override
  State<_ChapterTranslationDialog> createState() => _ChapterTranslationState();
}

final class _ChapterTranslationState extends State<_ChapterTranslationDialog>
    with WidgetsBindingObserver {
  late final _target = TextEditingController(text: widget.initialLanguage);
  late final _source = TextEditingController(
    text: widget.initialSourceLanguage,
  );
  BookTranslationLanguages get _languages =>
      (target: _target.text, source: widget.online ? _source.text : null);
  final _blocks = <BookTranslationBlock>[];
  BookTranslationProgress? _progress;
  CompletedTranslationView? _viewed;
  OpenAdoptedChapter? _openAdopted;
  CancellationToken? _token;
  String? _message;
  BookAssistantUsage? _usage;
  BookTranslationEstimate? _estimate;
  bool _completed = false, _adopted = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.accessChanges.addListener(_accessChanged);
    _accessChanged();
    unawaited(_refreshUsage());
  }

  void _accessChanged() {
    if (widget.allowed()) return;
    _token?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _token?.cancel();
  }

  Future<void> _run() async {
    if (_token != null || !widget.allowed()) return;
    final token = CancellationToken();
    final languages = _languages;
    setState(() {
      _token = token;
      _message = null;
      _progress = null;
      _viewed = null;
      _openAdopted = null;
      _completed = _adopted = false;
      _blocks.clear();
    });
    try {
      final completed = await widget.run(context, languages, token, (progress) {
        if (mounted && !token.isCancelled && widget.allowed()) {
          setState(() {
            if (_progress?.chapterIndex != progress.chapterIndex) {
              _blocks.clear();
            }
            _progress = progress;
            _blocks.add(progress.block);
          });
        }
      });
      token.check();
      if (completed == null) return;
      if (!completed) {
        _feedback('本轮已保存，重新核对剩余额度可继续翻译');
        return;
      }
      _completed = _blocks.isNotEmpty && _blocks.length == _blocks.last.total;
      _feedback(_whole ? '整书翻译完成' : '本章翻译完成');
    } on RequestCancelled {
      _feedback('已暂停，重新开始会读取已完成的段落');
    } on FormatException catch (error) {
      _feedback(error.message);
    } catch (_) {
      _feedback('翻译未完成，可重试');
    } finally {
      if (mounted) setState(() => _token = null);
      await _refreshUsage();
    }
  }

  Future<void> _adopt() async {
    if (_token != null || !_completed || !widget.allowed()) return;
    final token = CancellationToken();
    setState(() => _token = token);
    try {
      final viewed = _viewed;
      final OpenAdoptedChapter? open;
      if (viewed == null) {
        await widget.adopt!(_target.text, List.unmodifiable(_blocks), token);
        open = null;
      } else {
        open = await viewed.adopt(token);
      }
      token.check();
      if (!mounted || !widget.allowed()) return;
      setState(() {
        _adopted = true;
        _openAdopted = open;
        _message = '已采用本章译文';
      });
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      _feedback(error.message);
    } on Exception {
      _feedback('无法采用此译文');
    } finally {
      if (mounted) setState(() => _token = null);
    }
  }

  Future<void> _viewAdopted() async {
    if (_token != null || !widget.allowed()) return;
    final token = CancellationToken();
    setState(() => _token = token);
    try {
      await _openAdopted!(context, token);
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      _feedback(error.message);
    } on Exception {
      _feedback('暂时无法打开已采用的译文');
    } finally {
      token.cancel();
      if (mounted) setState(() => _token = null);
    }
  }

  Future<void> _viewCompleted() async {
    if (_token != null || !widget.allowed()) return;
    final token = CancellationToken();
    setState(() => _token = token);
    try {
      final viewed = await widget.viewCompleted!(context, _languages, token);
      token.check();
      if (viewed == null || !mounted || !widget.allowed()) return;
      setState(() {
        _viewed = viewed;
        _openAdopted = null;
        _progress = viewed.result.progress;
        _blocks
          ..clear()
          ..addAll(viewed.result.blocks);
        _completed = true;
        _adopted = false;
        _message = null;
      });
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      _feedback(error.message);
    } on Exception {
      _feedback('暂时无法打开已完成章节');
    } finally {
      if (mounted) setState(() => _token = null);
    }
  }

  Future<void> _reviewTerms() async {
    if (_token != null || !widget.allowed()) return;
    final token = CancellationToken();
    setState(() {
      _token = token;
      _message = null;
    });
    try {
      await widget.reviewTerms!(context, _languages, token);
    } on RequestCancelled {
      _feedback('术语复核已暂停');
    } on FormatException catch (error) {
      _feedback(error.message);
    } on Exception {
      _feedback('暂时无法复核术语');
    } finally {
      token.cancel();
      if (mounted) setState(() => _token = null);
    }
  }

  void _feedback(String message) {
    if (mounted && widget.allowed()) setState(() => _message = message);
  }

  Future<void> _refreshUsage() async {
    if (!mounted || !widget.allowed()) return;
    try {
      final usage = await widget.usage();
      if (mounted && widget.allowed()) setState(() => _usage = usage);
    } catch (_) {
      if (mounted && widget.allowed()) setState(() => _usage = null);
    }
  }

  Future<void> _estimateUsage() async {
    if (_token != null || !widget.allowed()) return;
    final token = CancellationToken();
    final languages = _languages;
    setState(() {
      _token = token;
      _estimate = null;
      _message = null;
    });
    try {
      final estimate = await widget.estimate(languages, token);
      token.check();
      if (mounted && widget.allowed()) setState(() => _estimate = estimate);
    } on RequestCancelled {
      _feedback('估算已暂停');
    } on FormatException catch (error) {
      _feedback(error.message);
    } on Exception {
      _feedback('暂时无法估算用量');
    } finally {
      if (mounted) setState(() => _token = null);
    }
  }

  Future<void> _editLimits(BookAssistantBudget current) async {
    final chosen = await showBookAssistantUsageLimits(
      context,
      current,
      widget.limitCeiling,
    );
    if (!mounted || !widget.allowed() || chosen == null) return;
    try {
      await widget.setLimits(chosen);
      await _refreshUsage();
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      _feedback(error.message);
    }
  }

  Future<void> _editDependencies() async {
    if (_token != null || !widget.allowed()) return;
    if (await widget.editDependencies!(context, _languages) &&
        mounted &&
        widget.allowed()) {
      setState(() {
        _estimate = null;
        _message = null;
      });
    }
  }

  void _languageChanged(String _) => setState(() {
    _blocks.clear();
    _progress = null;
    _viewed = null;
    _openAdopted = null;
    _completed = _adopted = false;
    _message = null;
    _estimate = null;
  });

  Widget _usageControls(bool busy) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      if (_usage case final usage?)
        Text(
          '今日用量（UTC） ${usage.requests}/${usage.budget.requests} 次 · '
          '${usage.characters}/${usage.budget.characters} 字符',
        ),
      if (_estimate case final estimate?)
        Text(
          widget.configured
              ? '剩余估算 ${estimate.requests} 次 · ${estimate.characters} ${widget.online ? "原文字符" : "请求字符"}'
              : '全量估算 ${estimate.requests} 次 · ${estimate.characters} 字符，已完成段落会复用',
        ),
      Wrap(
        children: [
          if (widget.editDependencies != null)
            TextButton(
              onPressed: busy ? null : _editDependencies,
              child: const Text('前章摘要'),
            ),
          TextButton(
            onPressed: busy || _target.text.trim().isEmpty
                ? null
                : _estimateUsage,
            child: const Text('估算用量'),
          ),
          if (_usage case final usage?)
            TextButton(
              onPressed: busy ? null : () => _editLimits(usage.budget),
              child: const Text('调整用量上限'),
            ),
        ],
      ),
    ],
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.accessChanges.removeListener(_accessChanged);
    _token?.cancel();
    _target.dispose();
    _source.dispose();
    super.dispose();
  }

  bool get _whole => widget.chapterCount > 1 || widget.viewCompleted != null;

  @override
  Widget build(BuildContext context) {
    if (!widget.allowed()) return const SizedBox.shrink();
    final busy = _token != null;
    return AlertDialog(
      title: Text(_whole ? '整书翻译' : '本章翻译'),
      scrollable: true,
      content: SizedBox(
        width: 580,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.scopeTitle),
            Text(widget.provider),
            _usageControls(busy),
            if (_whole) Text('范围 · 目录中 ${widget.chapterCount} 章，须提前下载'),
            if (widget.online)
              BookOnlineTranslationFields(
                source: _source,
                target: _target,
                enabled: !busy,
                readOnly: widget.lockLanguage,
                onChanged: _languageChanged,
              )
            else
              TextField(
                controller: _target,
                enabled: !busy,
                readOnly: widget.lockLanguage,
                maxLength: BookReadingAssistant.maxInputLength,
                decoration: const InputDecoration(labelText: '目标语言'),
                onChanged: _languageChanged,
              ),
            if (busy) const LinearProgressIndicator(),
            if (_message case final message?) Text(message),
            if (_progress case final progress?
                when progress.chapterCount > 1) ...[
              Text(
                '第 ${progress.chapterIndex + 1} / ${progress.chapterCount} 章',
              ),
              Text(progress.chapter.title),
            ],
            if (_blocks.isNotEmpty) ...[
              Text('${_blocks.length} / ${_blocks.last.total} 段'),
              SizedBox(
                height: (MediaQuery.sizeOf(context).height * .35).clamp(
                  96,
                  360,
                ),
                child: ListView.separated(
                  itemCount: _blocks.length,
                  itemBuilder: (_, index) => BookBilingualParagraph(
                    translated: _blocks[index].translated,
                    original: _blocks[index].original.quote,
                  ),
                  separatorBuilder: (_, _) => const Divider(),
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? _token!.cancel : () => Navigator.pop(context),
          child: Text(busy ? '暂停' : '关闭'),
        ),
        if (!busy && _progress != null && widget.readAloud != null)
          TextButton.icon(
            onPressed: () => widget.readAloud!(context, _progress!, _blocks),
            icon: const Icon(Icons.volume_up_outlined),
            label: const Text('双语朗读'),
          ),
        if (!busy &&
            _completed &&
            !_adopted &&
            (_viewed != null || widget.adopt != null))
          TextButton(onPressed: _adopt, child: const Text('采用本章译文')),
        if (!busy && _openAdopted != null)
          TextButton(onPressed: _viewAdopted, child: const Text('查看已采用译文')),
        if (!busy && widget.viewCompleted != null)
          TextButton(onPressed: _viewCompleted, child: const Text('查看已完成章节')),
        if (!busy && widget.reviewTerms != null)
          TextButton(onPressed: _reviewTerms, child: const Text('术语复核')),
        FilledButton(
          onPressed: busy || _target.text.trim().isEmpty ? null : _run,
          child: Text(
            widget.configured
                ? '核对模型请求'
                : _blocks.isEmpty
                ? '开始翻译'
                : '继续翻译',
          ),
        ),
      ],
    );
  }
}

Future<BookAssistantBudget?> showBookAssistantUsageLimits(
  BuildContext context,
  BookAssistantBudget current,
  BookAssistantBudget ceiling, {
  String title = '每日用量上限',
}) => showDialog<BookAssistantBudget>(
  context: context,
  builder: (_) => _UsageLimitDialog(current, ceiling, title),
);

final class _UsageLimitDialog extends StatefulWidget {
  const _UsageLimitDialog(this.current, this.ceiling, this.title);

  final BookAssistantBudget current, ceiling;
  final String title;

  @override
  State<_UsageLimitDialog> createState() => _UsageLimitState();
}

final class _UsageLimitState extends State<_UsageLimitDialog> {
  late final _requests = TextEditingController(
    text: '${widget.current.requests}',
  );
  late final _characters = TextEditingController(
    text: '${widget.current.characters}',
  );

  @override
  Widget build(BuildContext context) {
    final count = int.tryParse(_requests.text);
    final characters = int.tryParse(_characters.text);
    final valid =
        count != null &&
        count >= 1 &&
        count <= widget.ceiling.requests &&
        characters != null &&
        characters >= 1 &&
        characters <= widget.ceiling.characters;
    return AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _limitField(_requests, '请求次数', widget.ceiling.requests),
          _limitField(_characters, '字符数', widget.ceiling.characters),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: valid
              ? () => Navigator.pop(
                  context,
                  BookAssistantBudget(requests: count, characters: characters),
                )
              : null,
          child: const Text('保存上限'),
        ),
      ],
    );
  }

  Widget _limitField(
    TextEditingController controller,
    String label,
    int ceiling,
  ) => TextField(
    controller: controller,
    keyboardType: TextInputType.number,
    maxLength: ceiling.toString().length,
    decoration: InputDecoration(labelText: label, helperText: '1–$ceiling'),
    onChanged: (_) => setState(() {}),
  );

  @override
  void dispose() {
    _requests.dispose();
    _characters.dispose();
    super.dispose();
  }
}

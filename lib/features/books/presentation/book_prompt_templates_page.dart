import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_prompt_templates.dart';
import '../domain/book_assistant.dart';
import '../domain/book_prompt_template.dart';

part 'book_prompt_template_editor.dart';

typedef AuthorizePromptChange =
    Future<bool> Function(BuildContext context, Future<void> Function() change);

final class BookPromptTemplatesPage extends StatefulWidget {
  const BookPromptTemplatesPage({
    super.key,
    required this.templates,
    this.authorize,
    this.allowed,
    this.textAllowed,
    this.accessChanges,
    this.assistantUsesTemplates = true,
    this.initialPurpose = BookAssistantPurpose.translation,
  });

  final BookPromptTemplates templates;
  final AuthorizePromptChange? authorize;
  final bool Function()? allowed;
  final bool Function(String)? textAllowed;
  final Listenable? accessChanges;
  final bool assistantUsesTemplates;
  final BookAssistantPurpose initialPurpose;

  @override
  State<BookPromptTemplatesPage> createState() => _BookPromptTemplatesState();
}

final class _BookPromptTemplatesState extends State<BookPromptTemplatesPage> {
  late BookAssistantPurpose _purpose = widget.initialPurpose;
  late Future<(BookPromptHistory, BookPromptTemplate?)> _versions = _load(
    _purpose,
  );
  BookPromptTemplate? _draft;
  bool _editing = false, _busy = false;
  String? _message;

  bool get _allowed => widget.allowed?.call() ?? true;
  bool _canShow(BookPromptTemplate template) =>
      (widget.textAllowed?.call(template.name) ?? true) &&
      (widget.textAllowed?.call(template.instructions) ?? true);

  void _check() {
    if (!mounted || !_allowed) throw const RequestCancelled();
  }

  Future<(BookPromptHistory, BookPromptTemplate?)> _load(
    BookAssistantPurpose purpose,
  ) async {
    final history = await widget.templates.load(purpose, _check);
    final template = widget.templates.bookScoped && history.activeId == null
        ? (await BookPromptTemplates.global(
            widget.templates.db,
          ).load(purpose, _check)).active
        : history.active;
    return (history, template);
  }

  @override
  void initState() {
    super.initState();
    widget.accessChanges?.addListener(_accessChanged);
  }

  void _accessChanged() {
    if (!mounted) return;
    if (_allowed) {
      setState(() {
        if (widget.templates.bookScoped && !_busy) {
          _editing = false;
          _draft = null;
        }
      });
      return;
    }
    final route = ModalRoute.of(context);
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
  }

  @override
  void dispose() {
    widget.accessChanges?.removeListener(_accessChanged);
    super.dispose();
  }

  Future<void> _change(Future<BookPromptHistory> Function() write) async {
    if (_busy || !_allowed) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      Future<void> apply() async {
        _check();
        await write();
        _check();
      }

      final authorize = widget.authorize;
      if (authorize == null) {
        await apply();
      } else if (!await authorize(context, apply)) {
        return;
      }
      if (mounted && _allowed) {
        setState(() {
          _editing = false;
          _draft = null;
          _versions = _load(_purpose);
          _message = '已保存提示词设置';
        });
      }
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && _allowed) setState(() => _message = error.message);
    } on Exception {
      if (mounted && _allowed) setState(() => _message = '无法保存提示词设置');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _edit(BookPromptTemplate? template) => setState(() {
    _draft = template;
    _editing = true;
    _message = null;
  });

  @override
  Widget build(BuildContext context) {
    if (!_allowed) return const Scaffold();
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.templates.bookScoped ? '本书提示词' : '阅读提示词'),
      ),
      body: SafeArea(
        child: FutureBuilder<(BookPromptHistory, BookPromptTemplate?)>(
          future: _versions,
          builder: (context, snapshot) {
            if (snapshot.connectionState != ConnectionState.done) {
              return const Center(child: CircularProgressIndicator());
            }
            final data = snapshot.data;
            if (data == null) return const Center(child: Text('提示词版本无法读取'));
            final (history, active) = data;
            final draft = _draft;
            final visibleDraft = draft != null && _canShow(draft)
                ? draft
                : null;
            return ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (_message case final message?) Text(message),
                if (_editing)
                  _BookPromptEditor(
                    key: ValueKey((_purpose, visibleDraft?.id)),
                    purpose: _purpose,
                    original: visibleDraft,
                    busy: _busy,
                    allowed: _canShow,
                    cancel: () => setState(() {
                      _editing = false;
                      _draft = null;
                      _message = null;
                    }),
                    save: (draft) => _change(
                      () => widget.templates.save(
                        template: draft,
                        previous: history,
                        check: () => _requireTemplate(draft),
                      ),
                    ),
                  )
                else
                  ..._historyOptions(context, history, active),
              ],
            );
          },
        ),
      ),
    );
  }

  List<Widget> _historyOptions(
    BuildContext context,
    BookPromptHistory history,
    BookPromptTemplate? active,
  ) {
    final display = active == null || _canShow(active);
    final versions = history.versions.where(_canShow);
    return [
      DropdownButtonFormField<BookAssistantPurpose>(
        initialValue: _purpose,
        decoration: const InputDecoration(labelText: '用途'),
        items: [
          for (final purpose in BookAssistantPurpose.values)
            DropdownMenuItem(
              value: purpose,
              child: Text(_promptPurposeLabel(purpose)),
            ),
        ],
        onChanged: _busy
            ? null
            : (purpose) {
                if (purpose == null || purpose == _purpose) return;
                setState(() {
                  _purpose = purpose;
                  _message = null;
                  _versions = _load(purpose);
                });
              },
      ),
      ListTile(
        title: Text(display ? active?.name ?? '内置模板' : '当前模板受内容规则限制'),
        subtitle: Text(
          widget.templates.bookScoped && history.activeId == null
              ? '沿用默认模板'
              : '当前模板',
        ),
      ),
      if (!widget.assistantUsesTemplates) const Text('支持提示词的助手会使用已启用的版本。'),
      if (display)
        ExpansionTile(
          title: const Text('预览当前样例'),
          children: [_PromptSample(purpose: _purpose, template: active)],
        ),
      Wrap(
        spacing: 12,
        runSpacing: 8,
        children: [
          FilledButton(
            onPressed: _busy ? null : () => _edit(null),
            child: const Text('新建版本'),
          ),
          if (history.activeId != null)
            TextButton(
              onPressed: _busy ? null : () => _select(history, null),
              child: Text(widget.templates.bookScoped ? '恢复默认模板' : '恢复内置模板'),
            ),
        ],
      ),
      if (versions.isNotEmpty) ...[
        const Divider(),
        Text('版本历史', style: Theme.of(context).textTheme.titleMedium),
        for (final version in versions)
          ListTile(
            selected: history.activeId == version.id,
            title: Text(version.name),
            subtitle: Text(
              [
                version.placement.label,
                if (version.section != null) version.section!.label,
              ].join(' · '),
            ),
            onTap: _busy ? null : () => _edit(version),
            trailing: TextButton(
              onPressed: _busy || history.activeId == version.id
                  ? null
                  : () => _select(history, version),
              child: Text(history.activeId == version.id ? '已启用' : '启用'),
            ),
          ),
      ],
    ];
  }

  void _requireTemplate(BookPromptTemplate? template) {
    _check();
    if (template != null && !_canShow(template)) {
      throw const FormatException('当前规则限制这份提示词');
    }
  }

  Future<void> _select(
    BookPromptHistory history,
    BookPromptTemplate? template,
  ) => _change(
    () => widget.templates.activate(
      purpose: _purpose,
      previous: history,
      id: template?.id,
      check: () => _requireTemplate(template),
    ),
  );
}

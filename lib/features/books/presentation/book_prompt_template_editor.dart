part of 'book_prompt_templates_page.dart';

String _promptPurposeLabel(BookAssistantPurpose purpose) => switch (purpose) {
  BookAssistantPurpose.translation => '翻译',
  BookAssistantPurpose.question => '原文问答',
  BookAssistantPurpose.terminology => '术语提取',
  BookAssistantPurpose.summary => '总结',
  BookAssistantPurpose.creative => '创意试写',
  BookAssistantPurpose.creativeDirections => '引导式试写方向',
  BookAssistantPurpose.stageOutline => '阶段提纲',
  BookAssistantPurpose.storyFacts => '候选设定提取',
};

final class _BookPromptEditor extends StatefulWidget {
  const _BookPromptEditor({
    super.key,
    required this.purpose,
    required this.original,
    required this.busy,
    required this.allowed,
    required this.cancel,
    required this.save,
  });

  final BookAssistantPurpose purpose;
  final BookPromptTemplate? original;
  final bool busy;
  final bool Function(BookPromptTemplate) allowed;
  final VoidCallback cancel;
  final ValueChanged<BookPromptTemplate> save;

  @override
  State<_BookPromptEditor> createState() => _BookPromptEditorState();
}

final class _BookPromptEditorState extends State<_BookPromptEditor> {
  late final _name = TextEditingController(text: widget.original?.name);
  late final _text = TextEditingController(text: widget.original?.instructions);
  late BookPromptPlacement _placement =
      widget.original?.placement ?? BookPromptPlacement.append;
  late BookPromptSection _section =
      widget.original?.section ?? BookPromptSection.style;
  BookPromptTemplate? _preview;
  String? _message;

  @override
  void dispose() {
    _name.dispose();
    _text.dispose();
    super.dispose();
  }

  void _apply({required bool preview}) {
    try {
      final draft = BookPromptTemplate(
        purpose: widget.purpose,
        name: _name.text,
        placement: _placement,
        section: _placement == BookPromptPlacement.insert ? _section : null,
        instructions: _text.text,
      );
      if (!widget.allowed(draft)) throw const FormatException('当前规则限制这份提示词');
      if (preview) {
        setState(() {
          _preview = draft;
          _message = null;
        });
      } else {
        widget.save(draft);
      }
    } on FormatException catch (error) {
      setState(() => _message = error.message);
    }
  }

  void _clearPreview() => setState(() {
    _preview = null;
    _message = null;
  });

  @override
  Widget build(BuildContext context) {
    final canEdit = !widget.busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _promptPurposeLabel(widget.purpose),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        TextField(
          controller: _name,
          enabled: canEdit,
          maxLength: BookPromptTemplate.maxNameLength,
          decoration: const InputDecoration(labelText: '版本名称'),
          onChanged: (_) => _clearPreview(),
        ),
        DropdownButtonFormField<BookPromptPlacement>(
          initialValue: _placement,
          decoration: const InputDecoration(labelText: '合成方式'),
          items: [
            for (final mode in BookPromptPlacement.values)
              DropdownMenuItem(value: mode, child: Text(mode.label)),
          ],
          onChanged: canEdit
              ? (mode) {
                  if (mode == null) return;
                  _placement = mode;
                  _clearPreview();
                }
              : null,
        ),
        if (_placement == BookPromptPlacement.insert)
          DropdownButtonFormField<BookPromptSection>(
            initialValue: _section,
            decoration: const InputDecoration(labelText: '插入位置'),
            items: [
              for (final section in BookPromptSection.values)
                DropdownMenuItem(value: section, child: Text(section.label)),
            ],
            onChanged: canEdit
                ? (section) {
                    if (section == null) return;
                    _section = section;
                    _clearPreview();
                  }
                : null,
          ),
        TextField(
          controller: _text,
          enabled: canEdit,
          minLines: 3,
          maxLines: 8,
          maxLength: BookPromptTemplate.maxInstructionsLength,
          decoration: InputDecoration(
            labelText: '模板指令',
            helperText: BookPromptTemplate.variables(
              widget.purpose,
            ).map((v) => '{{$v}}').join('  '),
          ),
          onChanged: (_) => _clearPreview(),
        ),
        if (_message case final message?) Text(message),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            TextButton(
              onPressed: canEdit ? widget.cancel : null,
              child: const Text('取消'),
            ),
            OutlinedButton(
              onPressed: canEdit ? () => _apply(preview: true) : null,
              child: const Text('预览样例'),
            ),
            FilledButton(
              onPressed: canEdit ? () => _apply(preview: false) : null,
              child: const Text('保存并启用'),
            ),
          ],
        ),
        if (_preview case final preview? when widget.allowed(preview))
          _PromptSample(purpose: widget.purpose, template: preview),
      ],
    );
  }
}

final class _PromptSample extends StatelessWidget {
  const _PromptSample({required this.purpose, required this.template});

  final BookAssistantPurpose purpose;
  final BookPromptTemplate? template;

  String _sample(BookPromptTemplate? version) => BookPromptTemplate.render(
    purpose: purpose,
    quote: '潮汐到来前，岑舟把地图交给了守门人。',
    input: switch (purpose) {
      BookAssistantPurpose.translation => '英语',
      BookAssistantPurpose.question => '谁拿到了地图？',
      BookAssistantPurpose.terminology => '人名和地点',
      BookAssistantPurpose.summary => '概括主要动作',
      BookAssistantPurpose.creative => '改成第一人称',
      BookAssistantPurpose.creativeDirections => '保留守门人和地图，考虑交接前后的变化。',
      BookAssistantPurpose.stageOutline => '安排两章让岑舟与守门人重新会合。',
      BookAssistantPurpose.storyFacts => '区分人物认知与叙述者确认的道具归属。',
    },
    glossary: purpose == BookAssistantPurpose.translation
        ? [(source: '岑舟', translation: 'Cen Zhou')]
        : const [],
    template: version,
  );

  @override
  Widget build(BuildContext context) {
    final title = Theme.of(context).textTheme.titleSmall;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (template != null) ...[
          Text('内置样例', style: title),
          SelectableText(_sample(null)),
          const Divider(),
          Text('合成结果', style: title),
        ],
        SelectableText(_sample(template)),
      ],
    );
  }
}

import 'dart:convert';

import 'book_assistant.dart';
import 'book_text_version.dart';
import 'book_work_trial_direction.dart';
import 'book_story_candidate.dart';

/// A null revision explicitly selects the built-in prompt.
typedef BookPromptOverride = ({String? revision});

enum BookPromptPlacement {
  prepend('前置'),
  append('后置'),
  insert('按位置插入'),
  replace('完整替换');

  const BookPromptPlacement(this.label);
  final String label;
}

enum BookPromptSection {
  terms('术语'),
  style('风格'),
  output('输出要求');

  const BookPromptSection(this.label);
  final String label;
}

final class BookPromptTemplate {
  factory BookPromptTemplate({
    required BookAssistantPurpose purpose,
    required String name,
    required BookPromptPlacement placement,
    BookPromptSection? section,
    required String instructions,
  }) {
    final title = name.trim();
    final body = instructions.trim();
    if (title.isEmpty ||
        title.length > maxNameLength ||
        title.contains(_control) ||
        title.contains(RegExp(r'[\r\n\t]')) ||
        body.isEmpty ||
        body.length > maxInstructionsLength ||
        body.contains(_control) ||
        (placement == BookPromptPlacement.insert) != (section != null)) {
      throw const FormatException('请输入有效的模板名称、位置和指令');
    }
    final allowed = variables(purpose);
    if (_variable
        .allMatches(body)
        .any((match) => !allowed.contains(match[1]))) {
      throw const FormatException('模板含有当前用途不支持的变量');
    }
    return BookPromptTemplate._(purpose, title, placement, section, body);
  }

  BookPromptTemplate._(
    this.purpose,
    this.name,
    this.placement,
    this.section,
    this.instructions,
  );

  static const maxNameLength = 80;
  static const maxInstructionsLength = 2400;
  static const maxRenderedLength = 24000;
  static final _variable = RegExp(r'\{\{([^{}]*)\}\}');
  static final _control = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');

  final BookAssistantPurpose purpose;
  final String name, instructions;
  final BookPromptPlacement placement;
  final BookPromptSection? section;

  List<String?> get _fields => [
    name,
    placement.name,
    section?.name,
    instructions,
  ];
  late final String id = versionTextDigest(
    jsonEncode(['reading-prompt-v1', purpose.name, ..._fields]),
  );

  List<String?> toJson() => [id, ..._fields];

  static BookPromptTemplate decode(
    BookAssistantPurpose purpose,
    Object? value,
  ) {
    if (value case [
      final String id,
      final String name,
      final String placement,
      final String? section,
      final String instructions,
    ]) {
      final mode = BookPromptPlacement.values.asNameMap()[placement];
      final slot = BookPromptSection.values.asNameMap()[section];
      if (mode != null && (section == null || slot != null)) {
        final template = BookPromptTemplate(
          purpose: purpose,
          name: name,
          placement: mode,
          section: slot,
          instructions: instructions,
        );
        if (id == template.id) return template;
      }
    }
    throw const FormatException('提示词模板记录无效');
  }

  static List<String> variables(BookAssistantPurpose purpose) => [
    '正文',
    '输入',
    if (purpose == BookAssistantPurpose.translation) '术语',
  ];

  static String render({
    required BookAssistantPurpose purpose,
    required String quote,
    required String input,
    List<BookAssistantTerm> glossary = const [],
    BookPromptTemplate? template,
  }) {
    if (template != null && template.purpose != purpose) {
      throw const FormatException('提示词模板与当前用途不匹配');
    }
    final data = {
      '正文': quote,
      '输入': input,
      if (purpose == BookAssistantPurpose.translation)
        '术语': glossary.isEmpty
            ? '无已选术语'
            : glossary
                  .map((term) => '${term.source} → ${term.translation}')
                  .join('\n'),
    };
    final pattern = template?.placement == BookPromptPlacement.replace
        ? template!.instructions
        : _compose(purpose, glossary.isNotEmpty, template);
    final result = StringBuffer();
    void append(String text) {
      if (result.length + text.length > maxRenderedLength) {
        throw const FormatException('展开后的提示词过长，请缩小选区或简化指令');
      }
      result.write(text);
    }

    var cursor = 0;
    for (final match in _variable.allMatches(pattern)) {
      append(pattern.substring(cursor, match.start));
      append(data[match[1]]!);
      cursor = match.end;
    }
    append(pattern.substring(cursor));
    if (purpose == BookAssistantPurpose.creativeDirections) {
      append('\n\n${BookWorkTrialDirection.outputContract}');
    }
    if (purpose == BookAssistantPurpose.storyFacts) {
      append('\n\n${BookStoryCandidate.outputContract}');
    }
    return result.toString();
  }

  static String _compose(
    BookAssistantPurpose purpose,
    bool hasTerms,
    BookPromptTemplate? template,
  ) => [
    if (template?.placement == BookPromptPlacement.prepend)
      template!.instructions,
    switch (purpose) {
      BookAssistantPurpose.translation => '按请求的目标语言翻译原文，保留数字、否定和专名。',
      BookAssistantPurpose.question => '根据原文回答问题。依据不足时直说。',
      BookAssistantPurpose.terminology => '从原文提取与请求相关的术语。',
      BookAssistantPurpose.summary => '按请求概括原文中的事实。',
      BookAssistantPurpose.creative => '按请求改写选区，保留未要求修改的关键设定。',
      BookAssistantPurpose.creativeDirections => '根据当前选区和已知设定，提出可供选择的故事走向。',
      BookAssistantPurpose.stageOutline => '根据本次选定章节的阅读片段与已核对设定，拟定阶段写作提纲。',
      BookAssistantPurpose.storyFacts =>
        '从本次选区提取有明确出处的候选事实，可记录人物身份、事件、关系或道具归属。',
    },
    if (purpose == BookAssistantPurpose.translation && hasTerms)
      '采用以下术语对照。\n{{术语}}',
    if (template?.section == BookPromptSection.terms) template!.instructions,
    '使用清楚、简洁的表达。',
    if (template?.section == BookPromptSection.style) template!.instructions,
    switch (purpose) {
      BookAssistantPurpose.translation => '输出完整的译文。',
      BookAssistantPurpose.question => '回答须能用所给原文核对。',
      BookAssistantPurpose.terminology => '列出原词和简短释义。',
      BookAssistantPurpose.summary => '列出主要内容。',
      BookAssistantPurpose.creative => '输出可供对照的改写稿。',
      BookAssistantPurpose.creativeDirections => '让各个方案的行动或直接后果有所区别。',
      BookAssistantPurpose.stageOutline => '按章安排情节推进，明确有待核对的衔接。',
      BookAssistantPurpose.storyFacts => '按证据区分世界事实、人物认知与转述。',
    },
    if (template?.section == BookPromptSection.output) template!.instructions,
    if (purpose != BookAssistantPurpose.stageOutline) '原文\n{{正文}}',
    '请求\n{{输入}}',
    if (template?.placement == BookPromptPlacement.append)
      template!.instructions,
  ].join('\n\n');
}

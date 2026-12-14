import 'dart:convert';

import 'book_story_entry.dart';

/// Converts an approved model reply into an editable story outline.
abstract final class BookWorkOutline {
  static const _planLimit = 180;
  static const _issueLimit = 4;
  static const _issueLength = 120;
  static const _invalid = FormatException('模型未返回覆盖所选章节的有效提纲');
  static final _control = RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]');

  static const outputContract =
      '只返回 JSON 对象，字段为 title、chapters 和 unresolved。title 是 80 字以内的提纲名称。'
      'chapters 按所选章节顺序各返回一项，仅含整数 chapter 和一行写作安排 plan，'
      'plan 最多 $_planLimit 个 UTF-16 单元。写出每章的行动、动机和因果承接。'
      '区分已知设定、角色认知和拟写情节。只有提供的正文片段可用作来源。'
      '线索不足或无法核对的衔接写入 unresolved 数组，最多 $_issueLimit 条，每条最多 $_issueLength 字。';

  static BookStoryEntry decode(
    String reply, {
    required int first,
    required int last,
    required void Function(String) check,
  }) {
    if (first < 1 || last < first || reply.length > 12000) throw _invalid;
    final Object? decoded;
    try {
      decoded = jsonDecode(reply);
    } on FormatException {
      throw _invalid;
    }
    if (decoded
        case {
          'title': final String rawTitle,
          'chapters': final List chapters,
          'unresolved': final List issues,
        }
        when (decoded as Map).length == 3 &&
            chapters.length == last - first + 1 &&
            issues.length <= _issueLimit) {
      final title = _field(rawTitle, 80, check);
      final plan = <String>[];
      for (final (index, row) in chapters.indexed) {
        final number = first + index;
        if (row case {
          'chapter': final int chapter,
          'plan': final String text,
        } when row.length == 2 && chapter == number) {
          plan.add('第 $number 章 ${_field(text, _planLimit, check)}');
        } else {
          throw _invalid;
        }
      }
      if (issues.isNotEmpty) {
        plan.add('');
        plan.add('待核对');
        plan.addAll(
          issues.map((issue) => '• ${_field(issue, _issueLength, check)}'),
        );
      }
      final content = plan.join('\n');
      if (content.length > 3000) throw _invalid;
      check(content);
      return BookStoryEntry(
        kind: BookStoryEntryKind.outline,
        subject: title,
        content: content,
        activeChapters: (first: first, last: last),
      );
    }
    throw _invalid;
  }

  static String _field(Object? value, int limit, void Function(String) check) {
    if (value is! String ||
        value.isEmpty ||
        value.trim() != value ||
        value.length > limit ||
        _control.hasMatch(value) ||
        utf8.decode(utf8.encode(value)) != value) {
      throw _invalid;
    }
    check(value);
    return value;
  }
}

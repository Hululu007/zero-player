import 'dart:convert';

import 'book_story_entry.dart';
import 'book_text_version.dart';

/// A proposed fact carries an exact citation within the approved selection.
final class BookStoryCandidate {
  const BookStoryCandidate._(this.entry, this.evidence);

  final BookStoryEntry entry;
  final VersionAnchor evidence;

  static const limit = 6;
  static const instruction = '提取本次选区能举证的候选设定。';
  static const outputContract =
      '只返回 JSON 数组，最多 $limit 条，证据不足可返回空数组。每条包含 subject、property、'
      'content、perspective、quote、occurrence。前五项为字符串。quote 逐字引用所给选区，最多 320 个 UTF-16 单元。'
      'occurrence 是 quote 在选区中从 1 开始出现的次序。优先引用能区分重复位置的文字。'
      'perspective 填明确的知情人或叙述视角，空字符串只用于叙述者明确确认的事实。'
      '转述、猜测和人物所说的话只记录为该人物所知。按选区直接证据给出互不重复的候选。';
  static const _invalid = FormatException('候选设定或其原文证据无效');
  static final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]');

  static List<BookStoryCandidate> decode(String text, VersionAnchor selection) {
    if (text.length > 8192 ||
        selection.start < 0 ||
        selection.end - selection.start != selection.quote.length) {
      throw _invalid;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw _invalid;
    }
    if (decoded is! List || decoded.length > limit) throw _invalid;
    final facts = <(String, String, String, String)>{};
    final result = <BookStoryCandidate>[];
    for (final row in decoded) {
      if (row is! Map || row.length != 6) throw _invalid;
      final subject = _field(row['subject'], 80);
      final property = _field(row['property'], 80);
      final content = _field(row['content'], 240);
      final perspective = _field(row['perspective'], 80, allowEmpty: true);
      if (!facts.add((subject, property, content, perspective))) throw _invalid;
      result.add(
        BookStoryCandidate._(
          BookStoryEntry(
            kind: BookStoryEntryKind.fact,
            subject: subject,
            property: property,
            content: content,
            perspective: perspective,
          ),
          _evidence(row['quote'], row['occurrence'], selection),
        ),
      );
    }
    return List.unmodifiable(result);
  }

  static VersionAnchor _evidence(
    Object? quote,
    Object? occurrence,
    VersionAnchor selection,
  ) {
    if (quote is! String || quote.length > 320 || occurrence is! int) {
      throw _invalid;
    }
    try {
      return selection.quotedOccurrence(quote, occurrence);
    } on FormatException {
      throw _invalid;
    }
  }

  static String _field(Object? value, int limit, {bool allowEmpty = false}) {
    if (value is! String ||
        value.length > limit ||
        (!allowEmpty && value.isEmpty) ||
        value.trim() != value ||
        _controls.hasMatch(value) ||
        utf8.decode(utf8.encode(value)) != value) {
      throw _invalid;
    }
    return value;
  }
}

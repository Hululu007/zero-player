import 'dart:convert';

import 'book_story_candidate.dart';
import 'book_text_version.dart';

/// Generated chapter text and the observations to review before adoption.
final class BookWorkStageDraft {
  const BookWorkStageDraft._(
    this.text,
    this.summary,
    this.facts,
    this.unresolved,
  );

  final String text, summary;
  final List<BookStoryCandidate> facts;
  final List<String> unresolved;

  static const maxTextLength = 12000;
  static const summaryLimit = 320;
  static const issueLimit = 6;
  static const outputContract =
      '按阶段提纲及其已核对设定重写本章。保留本章叙述视角和因果关系。'
      '只返回 JSON 对象，四个字段为 text、summary、facts、unresolved。text 是可替换整章的正文，'
      'summary 是 $summaryLimit 个 UTF-16 单元内的情节摘要，供明确依赖本章的后续章节使用。'
      'facts 是最多六条带新稿证据的情节记录，优先核对人物位置、存亡、道具归属与时间。'
      '各项包含 subject、property、content、perspective、quote、occurrence。'
      '前五项为字符串，quote 是 text 的逐字引文，occurrence 是它从 1 开始的出现次数。'
      '人物转述或猜测须填写该知情人的 perspective，只有明确事实的视角留空。'
      '无法核对的隐含因果或设定放入 unresolved 字符串数组，最多 $issueLimit 条。';

  static const _invalid = FormatException('阶段稿或其一致性证据无效');

  static BookWorkStageDraft decode(
    String reply,
    VersionAnchor source,
    void Function(String) check,
  ) {
    if (reply.length > 24000) throw _invalid;
    final Object? decoded;
    try {
      decoded = jsonDecode(reply);
    } on FormatException {
      throw _invalid;
    }
    if (decoded is! Map ||
        decoded.length != 4 ||
        decoded['facts'] is! List ||
        decoded['unresolved'] is! List) {
      throw _invalid;
    }
    final text = _field(decoded['text'], maxTextLength);
    final summary = readSummary(decoded['summary']);
    if (text == source.quote) throw const FormatException('阶段稿与当前正文相同');
    final issues = decoded['unresolved'] as List;
    if (issues.length > issueLimit) throw _invalid;
    final unresolved = [for (final item in issues) _field(item, 240)];
    final display = VersionChapter(
      baseId: source.baseId,
      chapterId: source.chapterId,
      revision: source.displayVersion,
      displayPolicyVersion: versionTextDigest(text),
      paragraphs: [VersionParagraph(source.paragraphId, text)],
    );
    final facts = BookStoryCandidate.decode(
      jsonEncode(decoded['facts']),
      display.anchor(source.paragraphId, 0, text.length),
    );
    check(text);
    check(summary);
    for (final issue in unresolved) {
      check(issue);
    }
    for (final fact in facts) {
      check(fact.entry.searchable);
      check(fact.evidence.quote);
    }
    return BookWorkStageDraft._(
      text,
      summary,
      facts,
      List.unmodifiable(unresolved),
    );
  }

  static String readSummary(Object? value) => _field(value, summaryLimit);

  static String _field(Object? value, int limit) {
    if (value is! String ||
        value.trim().isEmpty ||
        value.contains('\u0000') ||
        value.length > limit ||
        utf8.decode(utf8.encode(value)) != value) {
      throw _invalid;
    }
    return value;
  }
}

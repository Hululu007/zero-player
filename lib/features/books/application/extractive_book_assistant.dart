import '../../../core/network/cancellation_token.dart';
import '../domain/book_assistant.dart';

/// Returns passages from the verified excerpt supplied by the local reader.
final class ExtractiveBookAssistant implements LocalBookAssistantProvider {
  const ExtractiveBookAssistant();

  static const purposes = {
    BookAssistantPurpose.question,
    BookAssistantPurpose.summary,
  };

  // Local extraction can process long reading ranges without a provider charge.
  static const dailyBudget = BookAssistantBudget(
    requests: 20000,
    characters: 82000000,
  );

  @override
  String get id => 'local-excerpts-v1';

  @override
  String get label => '本机摘录 · 从可见原文提取相关句子';

  static final _sentences = RegExp(r'[^.!?。！？\r\n]+[.!?。！？]*');
  static final _words = RegExp(r'[a-z0-9]+|[\u3400-\u9fff]+');
  static const _questionWords = {
    'a',
    'an',
    'the',
    'do',
    'does',
    'did',
    'who',
    'what',
    'where',
    'when',
    'why',
    'how',
    'which',
    'is',
    'are',
    'was',
    'were',
    'in',
    'of',
    'to',
    '什么',
    '为何',
    '为什么',
    '如何',
    '哪里',
    '是否',
    '怎样',
  };

  @override
  Future<String> complete(
    BookAssistantPrompt prompt,
    CancellationToken token,
  ) async {
    token.check();
    if (!purposes.contains(prompt.purpose)) {
      throw const FormatException('请选择本机问答或总结');
    }
    if (prompt.purpose == BookAssistantPurpose.summary) {
      final excerpt = extractSummary(prompt.quote);
      return excerpt.isEmpty ? '选区内没有可摘录的句子。' : excerpt;
    }

    final requested = _terms(prompt.input);
    String? answer;
    var score = 0;
    for (final passage in _passages(prompt.quote)) {
      token.check();
      final matches = _terms(passage).intersection(requested).length;
      if (matches <= score) continue;
      answer = passage;
      score = matches;
    }
    return answer == null ? '选区内没有找到与问题匹配的原句。' : _limit(answer);
  }

  static String extractSummary(String text) =>
      _passages(text).take(2).map(_limit).join('\n');

  static Iterable<String> _passages(String text) => _sentences
      .allMatches(text)
      .map((match) => match.group(0)!.trim())
      .where((part) => part.isNotEmpty);

  static String _limit(String text) => text.runes.length <= 320
      ? text
      : '${String.fromCharCodes(text.runes.take(320))}…';

  static Set<String> _terms(String text) {
    final terms = <String>{};
    for (final match in _words.allMatches(text.toLowerCase())) {
      final word = match.group(0)!;
      if (word.codeUnitAt(0) < 128 || word.length <= 2) {
        terms.add(word);
      } else {
        for (var i = 0; i < word.length - 1; i++) {
          terms.add(word.substring(i, i + 2));
        }
      }
    }
    return terms..removeAll(_questionWords);
  }
}

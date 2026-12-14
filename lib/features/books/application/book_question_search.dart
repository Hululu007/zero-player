import 'dart:math' as math;

import '../../../core/network/cancellation_token.dart';
import '../domain/book_question_answer.dart';
import '../domain/book_text_version.dart';

typedef BookQuestionSearchDocument = ({
  String title,
  String body,
  int visibleFrom,
  VersionAnchor Function(int, int) anchor,
});

typedef BookQuestionSearchHit = ({
  BookQuestionSource source,
  String preview,
  int score,
});

typedef BookQuestionSearchResult = ({
  List<BookQuestionSearchHit> hits,
  int eligible,
  int readable,
  int matched,
});

typedef BookQuestionReadBatch =
    Future<void> Function(
      List<int> chapters,
      void Function(int chapter, BookQuestionSearchDocument?) visit,
    );

typedef _MatchWindow = ({int start, int end, int first, int score});

/// Ranks actual display text from a caller-verified offline corpus.
/// Only passages eligible for review are retained beyond the current chapter.
final class BookQuestionSearch {
  BookQuestionSearch(String keywords) : _terms = _compile(keywords);

  static const maxKeywordsLength = 80;
  static const maxResults = 12;
  static final _separators = RegExp(r'[\s,，、;；]+');
  final List<RegExp> _terms;

  static List<RegExp> _compile(String input) {
    if (input.length > maxKeywordsLength) {
      throw const FormatException('请缩短检索关键词');
    }
    final words = input
        .toLowerCase()
        .split(_separators)
        .where((word) => word.isNotEmpty)
        .toSet();
    if (words.isEmpty || words.length > 8) {
      throw const FormatException('请输入 1–8 个检索关键词');
    }
    return [
      for (final word in words)
        RegExp(RegExp.escape(word), caseSensitive: false, unicode: true),
    ];
  }

  Future<BookQuestionSearchResult> scan(
    List<int> chapters,
    Future<BookQuestionSearchDocument?> Function(int) read,
    CancellationToken token,
    void Function(int checked, int eligible) progress,
  ) => scanBatches(
    chapters,
    (batch, visit) async {
      for (final number in batch) {
        token.check();
        visit(number, await read(number));
      }
    },
    token,
    progress,
    batchSize: 32,
  );

  Future<BookQuestionSearchResult> scanBatches(
    List<int> chapters,
    BookQuestionReadBatch read,
    CancellationToken token,
    void Function(int checked, int eligible) progress, {
    required int batchSize,
  }) async {
    if (batchSize < 1) throw ArgumentError.value(batchSize, 'batchSize');
    final hits = <BookQuestionSearchHit>[];
    var readable = 0;
    var matched = 0;

    void rank(int number, BookQuestionSearchDocument? chapter) {
      token.check();
      if (chapter != null) {
        readable++;
        final window = _window(chapter.body, chapter.visibleFrom);
        if (window != null) {
          matched++;
          if (hits.length < maxResults || hits.last.score < window.score) {
            hits.add(_hit(number, chapter, window));
            hits.sort((a, b) {
              final score = b.score.compareTo(a.score);
              return score == 0
                  ? a.source.number.compareTo(b.source.number)
                  : score;
            });
            if (hits.length > maxResults) hits.removeLast();
          }
        }
      }
    }

    progress(0, chapters.length);
    for (var start = 0; start < chapters.length; start += batchSize) {
      token.check();
      final end = math.min(start + batchSize, chapters.length);
      await read(chapters.sublist(start, end), rank);
      token.check();
      progress(end, chapters.length);
      await Future<void>.delayed(Duration.zero);
    }
    token.check();
    return (
      hits: List<BookQuestionSearchHit>.unmodifiable(hits),
      eligible: chapters.length,
      readable: readable,
      matched: matched,
    );
  }

  _MatchWindow? _window(String body, int visibleFrom) {
    final matches = <(int, int)>[
      for (final term in _terms)
        if (term.allMatches(body, visibleFrom).firstOrNull case final match?)
          (match.start, match.end),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    _MatchWindow? best;
    for (final (at, _) in matches) {
      var start = math.max(visibleFrom, at - 280);
      if (!versionTextBoundary(body, start)) start--;
      var end = math.min(
        start + BookQuestionScope.maxChapterLength,
        body.length,
      );
      if (!versionTextBoundary(body, end)) end--;
      final score = matches
          .where((match) => match.$1 >= start && match.$2 <= end)
          .length;
      if (best == null || score > best.score) {
        best = (start: start, end: end, first: at, score: score);
      }
    }
    return best;
  }

  BookQuestionSearchHit _hit(
    int number,
    BookQuestionSearchDocument chapter,
    _MatchWindow window,
  ) {
    final body = chapter.body;
    var start = math.max(window.start, window.first - 48);
    if (!versionTextBoundary(body, start)) start--;
    var end = math.min(start + 180, window.end);
    if (!versionTextBoundary(body, end)) end--;
    return (
      source: (
        number: number,
        title: chapter.title,
        anchor: chapter.anchor(window.start, window.end),
        excerpt:
            window.start != chapter.visibleFrom || window.end != body.length,
      ),
      preview:
          '${start > chapter.visibleFrom ? '…' : ''}'
          '${body.substring(start, end)}${end < body.length ? '…' : ''}',
      score: window.score,
    );
  }
}

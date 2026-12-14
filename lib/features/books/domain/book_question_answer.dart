import 'dart:convert';

import 'book_text_version.dart';

enum BookQuestionClaimKind { source, inference, insufficient }

enum BookQuestionUnit {
  chapter('章', '章节', '章号'),
  page('页', '页面', '页码');

  const BookQuestionUnit(this.measure, this.label, this.numberLabel);
  final String measure, label, numberLabel;
}

typedef BookQuestionClaim = ({
  BookQuestionClaimKind kind,
  String text,
  VersionAnchor? citation,
});
typedef BookQuestionExchange = ({String question, BookQuestionAnswer answer});

typedef BookQuestionSource = ({
  int number,
  String title,
  VersionAnchor anchor,
  bool excerpt,
});

/// The ordered, reader-selected sources for a single cross-chapter conversation.
final class BookQuestionScope {
  BookQuestionScope(Iterable<BookQuestionSource> sources)
    : this._(sources, null, BookQuestionUnit.chapter);

  BookQuestionScope.retrieved(
    Iterable<BookQuestionSource> sources, {
    required int through,
    required bool entireBook,
    BookQuestionUnit unit = BookQuestionUnit.chapter,
  }) : this._(sources, (through: through, entireBook: entireBook), unit);

  BookQuestionScope._(
    Iterable<BookQuestionSource> sources,
    this.retrieval,
    this.unit,
  ) : sources = List.unmodifiable(sources) {
    final minimum = retrieval == null ? 2 : 1;
    if (this.sources.length < minimum || this.sources.length > maxChapters) {
      throw FormatException('请选择 $minimum–$maxChapters 个离线${unit.label}');
    }
    final through = retrieval?.through;
    final ids = <String>{};
    var previous = 0;
    for (final source in this.sources) {
      if (source.number <= previous ||
          through != null && source.number > through ||
          !ids.add(source.anchor.chapterId) ||
          source.anchor.baseId != primary.baseId ||
          source.title.trim().isEmpty ||
          source.anchor.start < 0 ||
          source.anchor.end - source.anchor.start !=
              source.anchor.quote.length ||
          source.anchor.quote.trim().isEmpty ||
          source.anchor.quote.length > maxChapterLength) {
        throw const FormatException('问答的原文范围无效');
      }
      previous = source.number;
    }
  }

  static const maxChapters = 4;
  static const maxChapterLength = 2800;
  final List<BookQuestionSource> sources;
  final ({int through, bool entireBook})? retrieval;
  final BookQuestionUnit unit;

  String? get retrievalLabel => switch (retrieval) {
    (through: _, entireBook: true) => '整本离线检索',
    (:final through, entireBook: false) =>
      '已读范围 · 截至第 $through ${unit.measure}',
    null => null,
  };

  VersionAnchor get primary => sources.first.anchor;
  int get textLength =>
      sources.fold(0, (total, source) => total + source.anchor.quote.length);

  late final String digest = versionTextDigest(
    jsonEncode([
      if (unit == BookQuestionUnit.page) unit.name,
      for (final source in sources)
        [
          source.number,
          source.title,
          source.anchor.baseId,
          source.anchor.chapterId,
          source.anchor.paragraphId,
          source.anchor.displayVersion,
          source.anchor.paragraphDigest,
          source.anchor.start,
          source.anchor.end,
          source.anchor.quote,
          source.excerpt,
        ],
    ]),
  );

  void checkText(void Function(String) check) {
    for (final source in sources) {
      check(source.title);
      check(source.anchor.quote);
    }
  }

  BookQuestionSource sourceForCitation(VersionAnchor citation) {
    final source = sources
        .where((source) => source.anchor.chapterId == citation.chapterId)
        .firstOrNull;
    if (source == null) throw FormatException('出处不在所选${unit.label}内');
    source.anchor.rangeOf(citation);
    return source;
  }
}

final class BookQuestionAnswer {
  const BookQuestionAnswer._(
    this.scope,
    this._sourcesDigest,
    this.claims,
    this.followUps,
  );

  final VersionAnchor scope;
  final String? _sourcesDigest;
  final List<BookQuestionClaim> claims;
  final List<String> followUps;

  static const _claimLimit = 5;
  static const _textLimit = 360;
  static const _quoteLimit = 320;
  static const _followUpLimit = 3;
  static const _invalid = FormatException('模型未返回有效的逐条问答');
  static final _control = RegExp(r'[\x00-\x1f\x7f-\x9f\u2028\u2029]');

  static const _claimContract =
      '只返回 JSON 对象，包含 claims 和 followUps 两个数组。claims 有 1–$_claimLimit 条。'
      '每条的 kind 为 source、inference 或 insufficient，text 为最多 $_textLimit 个 UTF-16 单元的一行结论。';
  static const _followUpContract =
      '优先选能区分重复位置的引文。推断用 inference，证据不足用 insufficient，这两类只给 kind 和 text。'
      '对话历史仅供理解追问，不作为新结论的原文依据。followUps 可为空，或给最多 $_followUpLimit 个可继续问的问题，每个不超过 120 字。';
  static const outputContract =
      '$_claimContract'
      'source 只用于原文直接支持的结论，另给 quote 和 occurrence，quote 必须逐字来自 sourceText，'
      '最多 $_quoteLimit 个 UTF-16 单元，occurrence 是该引文在 sourceText 中从 1 开始的出现序号。'
      '$_followUpContract';
  static const _crossChapterContract =
      '$_claimContract'
      'source 另给整数 chapter、quote 和 occurrence。chapter 必须是 sources 中一项的 chapter 值，'
      'quote 必须逐字来自该项的 text，最多 $_quoteLimit 个 UTF-16 单元。'
      'occurrence 是该引文在该项 text 中从 1 开始的出现序号。每条原文结论只引用一个章节。'
      '材料有节选时，仅以已给出的文字为原文依据。$_followUpContract';

  static BookQuestionAnswer decode(
    String reply,
    VersionAnchor selection, {
    BookQuestionScope? sources,
  }) {
    if (reply.length > 12000) throw _invalid;
    final Object? decoded;
    try {
      decoded = jsonDecode(reply);
    } on FormatException {
      throw _invalid;
    }
    if (decoded
        case {'claims': final List claims, 'followUps': final List followUps}
        when (decoded as Map).length == 2 &&
            claims.isNotEmpty &&
            claims.length <= _claimLimit &&
            followUps.length <= _followUpLimit) {
      return BookQuestionAnswer._(
        selection,
        sources?.digest,
        List.unmodifiable(claims.map((row) => _claim(row, selection, sources))),
        List.unmodifiable(followUps.map((value) => _field(value, 120)).toSet()),
      );
    }
    throw _invalid;
  }

  static BookQuestionClaim _claim(
    Object? row,
    VersionAnchor selection,
    BookQuestionScope? sources,
  ) {
    if (row is! Map) throw _invalid;
    final kind = BookQuestionClaimKind.values.asNameMap()[row['kind']];
    if (kind == null) throw _invalid;
    final text = _field(row['text'], _textLimit);
    if (kind != BookQuestionClaimKind.source) {
      if (row.length != 2) throw _invalid;
      return (kind: kind, text: text, citation: null);
    }
    if (row case {
      'quote': final String quote,
      'occurrence': final int occurrence,
    } when quote.length <= _quoteLimit) {
      final source = _citationSource(row, selection, sources);
      try {
        return (
          kind: kind,
          text: text,
          citation: source.quotedOccurrence(quote, occurrence),
        );
      } on FormatException {
        throw const FormatException('回答的原文出处无法核对，请重新预览');
      }
    }
    throw _invalid;
  }

  static VersionAnchor _citationSource(
    Map row,
    VersionAnchor selection,
    BookQuestionScope? sources,
  ) {
    if (sources == null && row.length == 4) return selection;
    if (sources != null && row.length == 5 && row['chapter'] is int) {
      final source = sources.sources
          .where((source) => source.number == row['chapter'])
          .firstOrNull;
      if (source != null) return source.anchor;
      throw const FormatException('回答引用了所选范围以外的章节');
    }
    throw _invalid;
  }

  static String _field(Object? value, int limit) {
    if (value is! String ||
        value.isEmpty ||
        value.length > limit ||
        value.trim() != value ||
        _control.hasMatch(value) ||
        utf8.decode(utf8.encode(value)) != value) {
      throw _invalid;
    }
    return value;
  }

  void check(
    VersionAnchor selection,
    void Function(String) checkText, {
    BookQuestionScope? sources,
  }) {
    final range = selection.rangeOf(scope);
    if (range.start != 0 ||
        range.end != selection.quote.length ||
        _sourcesDigest != sources?.digest) {
      throw _invalid;
    }
    for (final claim in claims) {
      checkText(claim.text);
      if (claim.citation case final citation?) checkText(citation.quote);
    }
    for (final question in followUps) {
      checkText(question);
    }
  }
}

/// Only completed exchanges in the same approved reading range can be replayed.
final class BookQuestionHistory {
  BookQuestionHistory(Iterable<BookQuestionExchange> exchanges)
    : exchanges = List.unmodifiable(exchanges) {
    if (this.exchanges.length > maxExchanges) {
      throw const FormatException('每次只可带入最近两轮问答');
    }
  }

  static const maxExchanges = 2;
  final List<BookQuestionExchange> exchanges;

  late final _rows = [
    for (final turn in exchanges)
      {
        'question': turn.question,
        'claims': [
          for (final claim in turn.answer.claims)
            {'kind': claim.kind.name, 'text': claim.text},
        ],
      },
  ];
  late final String digest = versionTextDigest(jsonEncode(_rows));

  void check(
    VersionAnchor selection,
    void Function(String) checkText, {
    BookQuestionScope? sources,
  }) {
    for (final turn in exchanges) {
      checkText(turn.question);
      turn.answer.check(selection, checkText, sources: sources);
    }
  }

  String render(
    String instructions,
    String question,
    String sourceText, {
    BookQuestionScope? sources,
  }) {
    final material = jsonEncode({
      'question': question,
      if (sources?.unit == BookQuestionUnit.page) 'sourceUnit': 'page',
      if (sources == null)
        'sourceText': sourceText
      else
        'sources': [
          for (final source in sources.sources)
            {
              'chapter': source.number,
              'title': source.title,
              'text': source.anchor.quote,
              if (source.excerpt) 'excerpt': true,
            },
        ],
      if (_rows.isNotEmpty) 'history': _rows,
    });
    final contract = switch (sources?.unit) {
      null => BookQuestionAnswer.outputContract,
      BookQuestionUnit.chapter => BookQuestionAnswer._crossChapterContract,
      BookQuestionUnit.page =>
        'PDF 材料中的 chapter 表示页码。'
            '${BookQuestionAnswer._crossChapterContract.replaceFirst('一个章节', '一页')}',
    };
    return '$instructions\n\n本次核对材料\n$material'
        '\n\n$contract';
  }
}

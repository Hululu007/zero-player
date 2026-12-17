import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_replacement_pattern.dart';
import 'package:zero_player/features/books/data/legado/legado_rules.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';

void main() {
  final source = parseBookSourceRecord({
    'bookSourceName': '正文净化',
    'bookSourceUrl': 'https://book.fixture.example/',
    'ruleBookInfo': {
      'name': 'h1@text',
      'wordCount': r'span@text##.*：(?i)(\d+).*##$1',
    },
    'ruleContent': {
      'content': 'p@text',
      'replaceRegex':
          r'##^第\w{1,7}章(?:\S{0,16}\b|\h.+)\n|最新网址[：:][a-zA-Z\d\./:]+|章节报错.*|(?mi)^\s+',
    },
  });
  final parser = LegadoRules(source, source.endpoint, '');
  test(
    'archived word-count and chapter cleanup match fullwidth digits and Chinese letters',
    () async {
      Future<LegadoPage> parse(LegadoOperation op, String body) => runLegadoJob(
        LegadoJob(source, source.endpoint, op, input: body),
        CancellationToken(),
      );
      final info = await parse(
        LegadoOperation.details,
        '<span>总字数：１２３字</span><h1>春秋</h1>',
      );
      expect(info.books.single.wordCount, '１２３');
      final chapter = await parse(
        LegadoOperation.content,
        '<p>第十二章春风</p><p>晚风吹过。</p><p>第三章是一个篇名。</p><p>章节报错示例</p>',
      );
      expect(chapter.content, '晚风吹过。\n\n第三章是一个篇名。');
    },
  );
  test(
    'a flag switch is local to its group and retains following alternations',
    () {
      final mixed = legadoReplacementPattern(r'^A(?i)bc$|^xyz$');
      expect(mixed.hasMatch('abc'), isFalse);
      expect(mixed.hasMatch('ABC'), isTrue);
      expect(mixed.hasMatch('XYZ'), isTrue);
      final inner = legadoReplacementPattern(r'^(北|(?i)A|B)(?m)c$');
      expect(inner.hasMatch('bc'), isTrue);
      expect(inner.hasMatch('bC'), isFalse);
      expect(
        legadoReplacementPattern(r'(?i)abc(?-i)d').hasMatch('ABCD'),
        isFalse,
      );
      expect(legadoReplacementPattern(r'(?m)^x$').hasMatch('行\nx\n行'), isTrue);
      expect(legadoReplacementPattern(r'(?s)^甲.+乙$').hasMatch('甲\n乙'), isTrue);
    },
  );
  test(
    'Unicode word, space and digit classes work inside and outside brackets',
    () {
      expect(
        legadoReplacementPattern(r'^[\w]+[\s][\d]+$').hasMatch('中文_A　１２３'),
        isTrue,
      );
      expect(legadoReplacementPattern(r'^\W\w+\W$').hasMatch('《春秋》'), isTrue);
      expect(legadoReplacementPattern(r'\b秋\b').hasMatch('春秋'), isFalse);
      expect(legadoReplacementPattern(r'\B秋\b').hasMatch('春秋。'), isTrue);
      expect(legadoReplacementPattern(r'^\D\d\D$').hasMatch('第８章'), isTrue);
      expect(legadoReplacementPattern(r'\[|]').allMatches('[一]').length, 2);
      expect(
        legadoReplacementPattern(r'\Q(?i)+.[]\E').hasMatch('(?i)+.[]'),
        isTrue,
      );
    },
  );
  test('backreferences from another alternative never erase punctuation', () {
    expect(
      parser.cleanContent(
        '书名，作者：甲。下文——尾声。',
        r'##^(题头)|([，、。：；])(?=\1)|([…—～~※])(?=\2{2})',
      ),
      '书名，作者：甲。下文——尾声。',
    );
    expect(parser.cleanContent('甲。。乙', r'##(，)|([。])(?=\2)'), '甲。乙');
    expect(parser.cleanContent('末章[]：再见', r'##[]：'), '末章再见');
    expect(parser.cleanContent('末章]：再见', r'##[]：]'), '末章再见');
  });
  test(
    'possessive punctuation keeps capture numbering and does not backtrack',
    () {
      expect(
        parser.cleanContent('甲！？乙。”丙', r'##(^|[。！？]++”?+)##$1/'),
        '/甲！？/乙。”/丙',
      );
      expect(legadoReplacementPattern(r'[a]++a').hasMatch('aa'), isFalse);
      expect(legadoReplacementPattern(r'a?+a').hasMatch('a'), isFalse);
      expect(legadoReplacementPattern(r'a?+a').hasMatch('aa'), isTrue);
      expect(legadoReplacementPattern(r'a*+a').hasMatch('aaa'), isFalse);
      expect(
        legadoReplacementPattern(r'([。]++)([ab]+)\2').firstMatch('。。aa')?[2],
        'a',
      );
    },
  );
  test(
    'replacement references, escaped punctuation and source variables do not mix',
    () {
      expect(
        parser.cleanContent('第12章', r'##第(?<num>\d+)章##第${num}卷，$12'),
        '第12卷，122',
      );
      expect(parser.cleanContent('章', r'##章##\,\#www\.\"'), ',#www."');
      final variables = LegadoRules(
        source,
        source.endpoint,
        '',
        variables: const {'name': r'K\1\$1'},
      );
      expect(
        variables.cleanContent('原文', r'##(原文)##@get:{name} $1'),
        r'K\1\$1 原文',
      );
      expect(parser.cleanContent('正文(补充', r'##(##（'), '正文（补充');
      expect(parser.cleanContent('正文', r'##(##（'), '正文');
      expect(
        () => parser.cleanContent('甲' * 2000, '##甲##${"乙" * 251}'),
        throwsFormatException,
      );
    },
  );
}

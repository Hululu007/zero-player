import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_worker.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_rule_clues.dart';

void main() {
  BookSource source(Map<String, Object> content, {Map<String, Object>? toc}) =>
      parseBookSourceRecord({
        'bookSourceUrl': 'https://novel.example',
        'bookSourceName': '章节规则',
        'searchUrl': '/search?key={{key}}',
        'ruleContent': content,
        'ruleToc': ?toc,
      });
  test(
    'title substitutions are literal across a joined chapter, even with rule punctuation',
    () async {
      final src = source({
        'content': 'p@text',
        'replaceRegex': r'##^{{book.durChapterTitle}}\s+|@get:{ad}$',
      });
      const title = r'第(8)章 $1 ## 春.*';
      final part = BookChapter(title, src.endpoint.resolve('/8'), index: 7);
      final page = await runLegadoJob(
        LegadoJob(
          src,
          part.uri,
          LegadoOperation.cleanContent,
          input: '$title\n春.* 正文\n\n后页\n[广告]',
          variables: const {'ad': '[广告]'},
          chapter: part,
        ),
        CancellationToken(),
      );
      expect(page.content, '春.* 正文\n\n后页');
    },
  );

  test(
    'inline and full replacements keep chapter values distinct from capture references',
    () async {
      final src = source({
        'content': r'p@text##{{title}}\s+',
        'replaceRegex':
            r'##第(\d+)条##{{book.durChapterTitle}} / $1 / {{book.durChapterIndex}}###',
      });
      final part = BookChapter(r'章$1', src.endpoint.resolve('/4'), index: 3);
      final page = await runLegadoJob(
        LegadoJob(
          src,
          part.uri,
          LegadoOperation.content,
          chapter: part,
          input: r'<p>章$1 之前 第11条 / 第12条</p>',
        ),
        CancellationToken(),
      );
      expect(page.content, r'章$1 / 11 / 3');
    },
  );

  test(
    'formatJs participates in the saved source and risk review even without a wrapper',
    () {
      final src = source(
        {'content': 'p@text'},
        toc: {
          'formatJs': 'eval(title)',
          'isVip': 'b@text',
          'isPay': 'i@text',
          'preUpdateJs': '1',
          'updateTime': 'time@text',
        },
      );
      final restored = BookSource.fromJson(src.toJson());
      expect(restored.legado!.evaluationRules['formatJs'], 'eval(title)');
      expect(restored.legado!.cautions.join(), contains('目录标题'));
      expect(bookSourceHasDynamicCode(restored), isTrue);
    },
  );
}

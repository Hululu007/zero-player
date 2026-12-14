import 'dart:convert';

import '../domain/book.dart';
import '../domain/book_text_version.dart';
import '../domain/book_translation_dependencies.dart';
import 'book_reading_snapshot.dart';
import 'extractive_book_assistant.dart';

final class BookTranslationSummary {
  BookTranslationSummary(this.chapter, this.displayVersion, this.text);

  final BookChapter chapter;
  final String displayVersion, text;

  late final String _digest = versionTextDigest(
    jsonEncode([chapter.id, chapter.title, displayVersion, text]),
  );
}

/// Includes only the selected earlier summaries in a chapter's reviewed payload.
final class BookTranslationContext {
  BookTranslationContext(Iterable<BookTranslationSummary> summaries)
    : summaries = List.unmodifiable(summaries);

  final List<BookTranslationSummary> summaries;

  late final String digest = versionTextDigest(
    jsonEncode([for (final summary in summaries) summary._digest]),
  );

  late final String _reference = jsonEncode([
    for (final summary in summaries)
      {'章节': summary.chapter.title, '摘录': summary.text},
  ]);

  String appendTo(String prompt) =>
      '$prompt\n\n前章摘要（仅供承接人名、称谓和术语。仅翻译指定片段）：\n$_reference';
}

/// Collects required summaries once in catalog order before any dispatch.
final class BookWholeTranslationContexts {
  BookWholeTranslationContexts(this.dependencies, List<BookChapter> catalog)
    : _catalog = catalog {
    if (dependencies.isEmpty) return;
    final positions = {
      for (final (index, chapter) in catalog.indexed) chapter.id: index,
    };
    if (positions.length != catalog.length) throw _invalid;
    for (final entry in dependencies.chapters.entries) {
      final target = positions[entry.key];
      if (target == null) throw _invalid;
      final sources = <int>[];
      for (final id in entry.value) {
        final source = positions[id];
        if (source == null || source >= target) throw _invalid;
        sources.add(source);
        _sourceIndexes.add(source);
      }
      _predecessors[target] = sources..sort();
    }
  }

  static const _invalid = FormatException('所选摘要必须来自当前目录中的前章');
  final BookTranslationDependencies dependencies;
  final List<BookChapter> _catalog;
  final _predecessors = <int, List<int>>{};
  final _sourceIndexes = <int>{};
  final _summaries = <int, BookTranslationSummary>{};

  void capture(
    int index,
    BookReadingSnapshot source,
    void Function(String) checkText,
  ) {
    if (!_sourceIndexes.contains(index)) return;
    final chapter = _catalog[index];
    final text = ExtractiveBookAssistant.extractSummary(source.body);
    if (text.isEmpty) throw const FormatException('所选前章没有可用的原文摘要');
    checkText(chapter.title);
    checkText(text);
    _summaries[index] = BookTranslationSummary(
      chapter,
      source.chapter.displayVersion,
      text,
    );
  }

  BookTranslationContext? forChapter(int index) {
    final prior = _predecessors[index];
    return prior == null
        ? null
        : BookTranslationContext(prior.map((source) => _summaries[source]!));
  }

  bool canOverlap(int earlier, int later) =>
      _predecessors[later]?.contains(earlier) != true;

  Object? get identity => dependencies.isEmpty
      ? null
      : [
          dependencies.toJson(),
          for (final summary in _summaries.values) summary._digest,
        ];
}

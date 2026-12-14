import '../domain/book_text_version.dart';
import 'book_chapter_translation.dart';
import 'book_translation_glossary.dart';

final class BookTerminologyFinding {
  BookTerminologyFinding({
    required this.chapterIndex,
    required BookTranslationBlock block,
    required Iterable<BookGlossaryTerm> terms,
  }) : blockIndex = block.index,
       translationDigest = versionTextDigest(block.translated),
       terms = List.unmodifiable(terms);

  final int chapterIndex, blockIndex;
  final String translationDigest;
  final List<BookGlossaryTerm> terms;
}

final class BookTerminologyReview {
  BookTerminologyReview({
    required this.chapters,
    required this.totalChapters,
    required this.blocks,
    required this.terms,
    required this.matchedTerms,
    required Iterable<BookTerminologyFinding> findings,
  }) : findings = List.unmodifiable(findings);

  final int chapters, totalChapters, blocks, terms, matchedTerms;
  final List<BookTerminologyFinding> findings;
}

/// Compares each saved, aligned pair against the task's glossary.
final class BookTerminologyScanner {
  BookTerminologyScanner(BookGlossarySnapshot glossary, String language)
    : _terms = [
        for (final term in glossary.forLanguage(language))
          (term: term, pattern: _literalTranslation(term.translation)),
      ];

  final List<({BookGlossaryTerm term, RegExp pattern})> _terms;
  final _matched = <BookGlossaryTerm>{};
  final _findings = <BookTerminologyFinding>[];
  int _blocks = 0;

  void inspect(int chapterIndex, BookTranslationBlock block) {
    _blocks++;
    final missing = <BookGlossaryTerm>[];
    for (final (:term, :pattern) in _terms) {
      if (!block.original.quote.contains(term.source)) continue;
      _matched.add(term);
      if (!pattern.hasMatch(block.translated)) missing.add(term);
    }
    if (missing.isNotEmpty) {
      _findings.add(
        BookTerminologyFinding(
          chapterIndex: chapterIndex,
          block: block,
          terms: missing,
        ),
      );
    }
  }

  BookTerminologyReview finish(int chapters, int totalChapters) =>
      BookTerminologyReview(
        chapters: chapters,
        totalChapters: totalChapters,
        blocks: _blocks,
        terms: _terms.length,
        matchedTerms: _matched.length,
        findings: _findings,
      );

  static final _wordCharacter = RegExp(r'[A-Za-z0-9_]');

  static RegExp _literalTranslation(String text) {
    final before = _wordCharacter.hasMatch(text[0])
        ? r'(?:^|[^A-Za-z0-9_])'
        : '';
    final after = _wordCharacter.hasMatch(text[text.length - 1])
        ? r'(?![A-Za-z0-9_])'
        : '';
    return RegExp(
      '$before${RegExp.escape(text)}$after',
      caseSensitive: false,
      unicode: true,
    );
  }
}

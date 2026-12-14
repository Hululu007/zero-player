import 'dart:math' as math;

import '../../../core/network/cancellation_token.dart';
import 'book_text_version.dart';

enum BookAssistantPurpose {
  translation,
  question,
  terminology,
  summary,
  creative,
  creativeDirections,
  stageOutline,
  storyFacts;

  bool get isCreative =>
      this == creative || this == creativeDirections || this == stageOutline;
  bool get workOnly => isCreative || this == storyFacts;
}

typedef BookAssistantTerm = ({String source, String translation});
typedef BookTranslationLanguages = ({String target, String? source});

final class BookAssistantPrompt {
  const BookAssistantPrompt({
    required this.id,
    required this.purpose,
    required this.template,
    required this.quote,
    required this.input,
    this.glossary = const [],
    this.renderedPrompt,
  });

  final String id, template, quote, input;
  final BookAssistantPurpose purpose;
  final List<BookAssistantTerm> glossary;
  final String? renderedPrompt;
  int get characters => countCharacters(quote, input, glossary, renderedPrompt);

  static int countCharacters(
    String quote,
    String input,
    List<BookAssistantTerm> glossary,
    String? renderedPrompt,
  ) => math.max(
    quote.length + input.length + termCharacters(glossary),
    renderedPrompt?.length ?? 0,
  );

  static int termCharacters(Iterable<BookAssistantTerm> terms) {
    var characters = 0;
    for (final term in terms) {
      characters += term.source.length + term.translation.length;
    }
    return characters;
  }
}

final class BookAssistantResult {
  const BookAssistantResult(this.text, {this.citation});
  final String text;
  final VersionAnchor? citation;
}

/// Implementations process the supplied text in the current app process.
/// HTTPS services need a separate access path with explicit external consent.
abstract interface class LocalBookAssistantProvider {
  String get id;
  String get label;

  Future<String> complete(BookAssistantPrompt prompt, CancellationToken token);
}

final class BookAssistantBudget {
  const BookAssistantBudget({this.requests = 12, this.characters = 48000});
  final int requests, characters;
}

typedef BookAssistantUsage = ({
  int requests,
  int characters,
  BookAssistantBudget budget,
});

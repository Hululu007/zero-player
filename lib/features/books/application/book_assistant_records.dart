part of 'book_reading_assistant.dart';

typedef _AssistantRecord = ({
  String? result,
  int attempt,
  ModelTokenUsage? tokens,
  String sourceId,
});

final class _BookAssistantRecords {
  const _BookAssistantRecords(this.store);

  final BookStore store;

  static final _id = RegExp(r'^[a-f0-9]{64}$');
  static const _invalid = FormatException('阅读任务记录损坏');

  String _key(Book book, String promptId) =>
      'books_assistant:${book.id}:$promptId';

  Future<_AssistantRecord?> read(Book book, BookAssistantPrompt prompt) async {
    final value = await store.readBookValue(book, _key(book, prompt.id));
    if (value == null) return null;
    if (value
        case {
          'version': 1,
          'purpose': 'creative',
          'status': 'linked',
          'source': final String source,
          'digest': final String digest,
        }
        when prompt.purpose == BookAssistantPurpose.creative &&
            _id.hasMatch(source) &&
            source != prompt.id &&
            _id.hasMatch(digest)) {
      // Links always point to a complete result, even after repeated redoes.
      final original = await store.readBookValue(book, _key(book, source));
      final record = _decode(original, prompt.purpose, source);
      if (record.result case final text?
          when versionTextDigest(text) == digest) {
        return record;
      }
      throw _invalid;
    }
    return _decode(value, prompt.purpose, prompt.id);
  }

  _AssistantRecord _decode(
    Object? value,
    BookAssistantPurpose purpose,
    String sourceId,
  ) {
    if (value is Map &&
        value['version'] == 1 &&
        value['purpose'] == purpose.name) {
      final attempt = value['attempt'] ?? 0;
      if (attempt is int && attempt >= 0) {
        if (value['status'] == 'pending') {
          return (
            result: null,
            attempt: attempt,
            tokens: null,
            sourceId: sourceId,
          );
        }
        if (value case {'status': 'complete', 'result': final String result}
            when result.isNotEmpty &&
                result.length <= _maxAssistantResultLength) {
          final tokens = switch (value['tokens']) {
            null => null,
            [final int input, final int output]
                when input >= 0 && output >= 0 =>
              (input: input, output: output),
            _ => throw const FormatException('模型用量记录损坏'),
          };
          return (
            result: result,
            attempt: attempt,
            tokens: tokens,
            sourceId: sourceId,
          );
        }
      }
    }
    throw _invalid;
  }

  Future<void> linkStageReply(
    Book book,
    BookAssistantPrompt prompt,
    String sourceId,
    String text,
  ) => store.writeBookValue(book, _key(book, prompt.id), {
    'version': 1,
    'purpose': prompt.purpose.name,
    'status': 'linked',
    'source': sourceId,
    'digest': versionTextDigest(text),
  });

  Future<void> save(
    Book book,
    BookAssistantPrompt prompt, {
    String? result,
    int? attempt,
    ModelTokenUsage? tokens,
  }) => store.writeBookValue(book, _key(book, prompt.id), {
    'version': 1,
    'purpose': prompt.purpose.name,
    'status': result == null ? 'pending' : 'complete',
    'attempt': ?attempt,
    'result': ?result,
    if (tokens != null) 'tokens': [tokens.input, tokens.output],
  });
}

const _maxAssistantResultLength = 24000;

void _checkAssistantResult(
  BookAssistantPurpose purpose,
  String text,
  VersionAnchor selection,
  void Function(String) check,
) {
  check(text);
  switch (purpose) {
    case BookAssistantPurpose.creativeDirections:
      for (final option in BookWorkTrialDirection.decode(text)) {
        check(option.title);
        check(option.impact);
        check(option.direction);
      }
    case BookAssistantPurpose.storyFacts:
      for (final candidate in BookStoryCandidate.decode(text, selection)) {
        check(candidate.entry.searchable);
        check(candidate.evidence.quote);
      }
    default:
      break;
  }
}

BookAssistantResult _result(
  BookAssistantPrompt prompt,
  VersionAnchor selection,
  String text,
) => BookAssistantResult(
  text,
  citation:
      prompt.purpose.workOnly ||
          prompt.purpose == BookAssistantPurpose.translation
      ? null
      : selection,
);

import 'dart:convert';

import 'book_text_version.dart';

typedef AdoptedTranslationBlock = ({int start, int end, String text});

typedef ChapterTranslationSettings = ({
  String provider,
  String glossary,
  String? prompt,
});

typedef AdoptedTranslationOrigin = ({
  String proof,
  ChapterTranslationSettings settings,
});

ChapterTranslationSettings chapterTranslationSettings(
  String provider,
  String glossary,
  String? prompt,
) =>
    (provider: versionTextDigest(provider), glossary: glossary, prompt: prompt);

/// A reader-selected translation of one exact visible chapter body.
final class AdoptedChapterTranslation {
  AdoptedChapterTranslation(
    this.language,
    this.source,
    List<AdoptedTranslationBlock> blocks, {
    this.origin,
  }) : blocks = List.unmodifiable(blocks);

  final String language;
  final String source;
  final List<AdoptedTranslationBlock> blocks;
  final AdoptedTranslationOrigin? origin;
  late final String digest = versionTextDigest(jsonEncode(_alignedText()));

  bool sameRevision(AdoptedChapterTranslation other) =>
      digest == other.digest && origin?.settings == other.origin?.settings;

  int blockAt(int offset) {
    var low = 0;
    var high = blocks.length - 1;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      if (offset < blocks[middle].end) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    return low;
  }

  bool rangesFit(String body) => blocks.every(
    (block) =>
        versionTextBoundary(body, block.start) &&
        versionTextBoundary(body, block.end),
  );

  List<Object> _alignedText() => [
    language,
    source,
    [
      for (final block in blocks) [block.start, block.end, block.text],
    ],
  ];

  List<Object> toJson() => [
    ..._alignedText(),
    if (origin case final value?)
      [
        value.proof,
        value.settings.provider,
        value.settings.glossary,
        value.settings.prompt,
      ],
  ];

  static AdoptedChapterTranslation decode(Object? raw) {
    if (raw
        case [final String language, final String source, final List parts] ||
            [final String language, final String source, final List parts, _]
        when language.isNotEmpty &&
            language.length <= 2000 &&
            language == language.trim() &&
            _hash.hasMatch(source) &&
            parts.isNotEmpty &&
            parts.length <= 20000) {
      final blocks = <AdoptedTranslationBlock>[];
      var end = 0;
      for (final part in parts) {
        if (part case [final int start, final int limit, final String text]
            when start >= end &&
                limit > start &&
                limit <= 32 * 1024 * 1024 &&
                validBlockText(text)) {
          blocks.add((start: start, end: limit, text: text));
          end = limit;
        } else {
          throw _invalid;
        }
      }
      return AdoptedChapterTranslation(
        language,
        source,
        blocks,
        origin: (raw as List).length == 4 ? _decodeOrigin(raw[3]) : null,
      );
    }
    throw _invalid;
  }

  static AdoptedTranslationOrigin _decodeOrigin(Object? raw) => switch (raw) {
    [
      final String proof,
      final String provider,
      final String glossary,
      final prompt,
    ]
        when [proof, provider, glossary].every(_hash.hasMatch) &&
            (prompt == null || prompt is String && _hash.hasMatch(prompt)) =>
      (
        proof: proof,
        settings: (
          provider: provider,
          glossary: glossary,
          prompt: prompt as String?,
        ),
      ),
    _ => throw _invalid,
  };

  static bool validBlockText(String text) =>
      text.length <= 24000 && text.trim().isNotEmpty;

  static final _hash = RegExp(r'^[a-f0-9]{64}$');
  static const _invalid = FormatException('已采用的译文记录无效');
}

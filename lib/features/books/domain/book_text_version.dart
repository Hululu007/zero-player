import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Hash exact text; layout, font and viewport never enter text identity.
String versionTextDigest(String text) =>
    sha256.convert(utf8.encode(text)).toString();

/// A displayed paragraph is distinct from its protected source text.
final class VersionParagraph {
  const VersionParagraph(this.id, this.text, {this.sourceDigest});
  final String id, text;

  /// Protected block identity for CAS; it is never a display/selection digest.
  final String? sourceDigest;
  String get digest => versionTextDigest(text);
}

final class VersionChapter {
  VersionChapter({
    required this.baseId,
    required this.chapterId,
    required this.revision,
    required this.displayPolicyVersion,
    required List<VersionParagraph> paragraphs,
  }) : paragraphs = List.unmodifiable(paragraphs);

  final String baseId, chapterId, revision, displayPolicyVersion;
  final List<VersionParagraph> paragraphs;

  /// Includes paragraph boundaries so concatenation cannot alias another text.
  late final String displayVersion = versionTextDigest(
    jsonEncode([
      baseId,
      chapterId,
      displayPolicyVersion,
      for (final p in paragraphs) [p.id, p.digest],
    ]),
  );

  VersionAnchor anchor(String paragraphId, int start, int end) {
    final paragraph = paragraphs.singleWhere((p) => p.id == paragraphId);
    if (start < 0 ||
        end <= start ||
        end > paragraph.text.length ||
        !versionTextBoundary(paragraph.text, start) ||
        !versionTextBoundary(paragraph.text, end)) {
      throw const FormatException('无效的 UTF-16 选区');
    }
    return VersionAnchor(
      baseId: baseId,
      chapterId: chapterId,
      paragraphId: paragraphId,
      displayVersion: displayVersion,
      paragraphDigest: paragraph.digest,
      start: start,
      end: end,
      quote: paragraph.text.substring(start, end),
    );
  }

  Iterable<VersionAnchor> blocks(int maxLength) sync* {
    if (maxLength < 2) throw ArgumentError.value(maxLength);
    for (final paragraph in paragraphs) {
      final text = paragraph.text;
      final digest = paragraph.digest;
      var start = 0;
      while (start < text.length) {
        var end = (start + maxLength).clamp(0, text.length);
        if (!versionTextBoundary(text, end)) end--;
        final quote = text.substring(start, end);
        if (quote.trim().isNotEmpty) {
          yield VersionAnchor(
            baseId: baseId,
            chapterId: chapterId,
            paragraphId: paragraph.id,
            displayVersion: displayVersion,
            paragraphDigest: digest,
            start: start,
            end: end,
            quote: quote,
          );
        }
        start = end;
      }
    }
  }

  /// Exact match only. Changed text requires explicit migration in a later phase.
  bool resolves(VersionAnchor anchor) {
    if (anchor.baseId != baseId ||
        anchor.chapterId != chapterId ||
        anchor.displayVersion != displayVersion) {
      return false;
    }
    final p = paragraphs.where((p) => p.id == anchor.paragraphId).firstOrNull;
    return p != null &&
        p.digest == anchor.paragraphDigest &&
        anchor.start >= 0 &&
        anchor.end > anchor.start &&
        anchor.end <= p.text.length &&
        versionTextBoundary(p.text, anchor.start) &&
        versionTextBoundary(p.text, anchor.end) &&
        p.text.substring(anchor.start, anchor.end) == anchor.quote;
  }
}

final class VersionAnchor {
  const VersionAnchor({
    required this.baseId,
    required this.chapterId,
    required this.paragraphId,
    required this.displayVersion,
    required this.paragraphDigest,
    required this.start,
    required this.end,
    required this.quote,
  });
  final String baseId, chapterId, paragraphId, displayVersion;
  final String paragraphDigest, quote;
  final int start, end;

  /// Finds an exact occurrence in this approved range, including repeated text.
  VersionAnchor quotedOccurrence(String text, int occurrence) {
    if (text.trim().isEmpty ||
        occurrence < 1 ||
        occurrence > quote.length ||
        start < 0 ||
        end - start != quote.length ||
        utf8.decode(utf8.encode(text)) != text) {
      throw const FormatException('引用的文字或序号无效');
    }
    var from = -1;
    for (var number = 0; number < occurrence; number++) {
      from = quote.indexOf(text, from + 1);
      if (from < 0) throw const FormatException('在获准范围内找不到该处引文');
    }
    final to = from + text.length;
    if (!versionTextBoundary(quote, from) || !versionTextBoundary(quote, to)) {
      throw const FormatException('引文未对齐 UTF-16 边界');
    }
    return VersionAnchor(
      baseId: baseId,
      chapterId: chapterId,
      paragraphId: paragraphId,
      displayVersion: displayVersion,
      paragraphDigest: paragraphDigest,
      start: start + from,
      end: start + to,
      quote: text,
    );
  }

  ({int start, int end}) rangeOf(VersionAnchor nested) {
    final from = nested.start - start;
    final to = nested.end - start;
    if (nested.baseId != baseId ||
        nested.chapterId != chapterId ||
        nested.paragraphId != paragraphId ||
        nested.displayVersion != displayVersion ||
        nested.paragraphDigest != paragraphDigest ||
        end - start != quote.length ||
        from < 0 ||
        to <= from ||
        to > quote.length ||
        !versionTextBoundary(quote, from) ||
        !versionTextBoundary(quote, to) ||
        quote.substring(from, to) != nested.quote) {
      throw const FormatException('原文出处已变化，请重新核对');
    }
    return (start: from, end: to);
  }
}

bool versionTextBoundary(String text, int offset) =>
    offset >= 0 &&
    offset <= text.length &&
    (offset == 0 ||
        offset == text.length ||
        !(text.codeUnitAt(offset - 1) >= 0xd800 &&
            text.codeUnitAt(offset - 1) <= 0xdbff &&
            text.codeUnitAt(offset) >= 0xdc00 &&
            text.codeUnitAt(offset) <= 0xdfff));

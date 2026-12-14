import 'package:flutter/material.dart';

enum BookTranslationDisplay {
  bilingual('双语'),
  translated('仅译文'),
  original('原文');

  const BookTranslationDisplay(this.label);
  final String label;
}

final class BookBilingualParagraph extends StatelessWidget {
  const BookBilingualParagraph({
    super.key,
    required this.translated,
    required this.original,
    this.display = BookTranslationDisplay.bilingual,
  });

  final String translated;
  final String? original;
  final BookTranslationDisplay display;

  @override
  Widget build(BuildContext context) {
    final source = original;
    if (source == null || display == BookTranslationDisplay.translated) {
      return SelectableText(translated);
    }
    if (display == BookTranslationDisplay.original) {
      return SelectableText(source);
    }
    final targetText = SelectableText(translated);
    final sourceText = SelectableText(
      source,
      style: Theme.of(context).textTheme.bodySmall,
    );
    final fontSize = Theme.of(context).textTheme.bodyMedium?.fontSize ?? 14;
    final columnWidth =
        240 * MediaQuery.textScalerOf(context).scale(fontSize) / fontSize;
    return LayoutBuilder(
      builder: (context, constraints) =>
          constraints.maxWidth >= 2 * columnWidth + 24
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: targetText),
                const SizedBox(width: 24),
                Expanded(child: sourceText),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [targetText, const SizedBox(height: 4), sourceText],
            ),
    );
  }
}

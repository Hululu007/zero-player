import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../domain/reading_mark.dart';
import 'book_translated_speech_page.dart' show BilingualSpeechChapterTurn;

typedef TranslationBookmark = ({int offset, String excerpt});

typedef TranslationReaderNavigation = ({
  int initialOffset,
  Future<List<TranslationBookmark>> Function() loadBookmarks,
  Future<void> Function(ReadingRange) saveBookmark,
});

final class AdoptedTranslationExit {
  const AdoptedTranslationExit.update(this.updateLanguage)
    : sourceOffset = null,
      speech = null;
  const AdoptedTranslationExit.original(this.sourceOffset)
    : updateLanguage = null,
      speech = null;
  const AdoptedTranslationExit.speech(this.speech)
    : updateLanguage = null,
      sourceOffset = null;

  final String? updateLanguage;
  final int? sourceOffset;
  final ({String language, BilingualSpeechChapterTurn turn})? speech;
}

Future<int?> chooseTranslationParagraph(
  BuildContext context, {
  required int selected,
  required int count,
  required List<({int index, String excerpt})> bookmarks,
  required bool bookmarksUnavailable,
  required Listenable accessChanges,
  required bool Function() allowed,
}) => showDialog<int>(
  context: context,
  builder: (context) {
    var paragraph = selected + 1;
    return StatefulBuilder(
      builder: (context, update) => ListenableBuilder(
        listenable: accessChanges,
        builder: (context, _) => AlertDialog(
          title: const Text('段落定位'),
          scrollable: true,
          content: allowed()
              ? SizedBox(
                  width: 352,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextFormField(
                        initialValue: '$paragraph',
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        decoration: InputDecoration(labelText: '段号 1–$count'),
                        onChanged: (value) => update(() {
                          paragraph = int.tryParse(value) ?? 0;
                        }),
                        onFieldSubmitted: (_) {
                          if (allowed() &&
                              paragraph >= 1 &&
                              paragraph <= count) {
                            Navigator.pop(context, paragraph - 1);
                          }
                        },
                      ),
                      if (bookmarksUnavailable)
                        const Padding(
                          padding: EdgeInsets.only(top: 12),
                          child: Text('暂时无法读取书签'),
                        ),
                      if (bookmarks.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.only(top: 12),
                          child: Text('本章书签'),
                        ),
                        SizedBox(
                          height: (MediaQuery.sizeOf(context).height * .28)
                              .clamp(72, 192),
                          child: ListView.builder(
                            itemCount: bookmarks.length,
                            itemBuilder: (context, position) {
                              final bookmark = bookmarks[position];
                              return ListTile(
                                title: Text(
                                  bookmark.excerpt,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text('第 ${bookmark.index + 1} 段'),
                                onTap: () {
                                  if (allowed()) {
                                    Navigator.pop(context, bookmark.index);
                                  }
                                },
                              );
                            },
                          ),
                        ),
                      ],
                    ],
                  ),
                )
              : const Text('当前规则限制访问'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: allowed() && paragraph >= 1 && paragraph <= count
                  ? () => Navigator.pop(context, paragraph - 1)
                  : null,
              child: const Text('前往段落'),
            ),
          ],
        ),
      ),
    );
  },
);

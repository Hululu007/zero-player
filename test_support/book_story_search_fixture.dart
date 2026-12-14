import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';

import 'book_work_continuity_fixture.dart';

const storySearchChapters = {
  1: '第一卷 第 1 章 渡口',
  2: '第一卷 第 2 章 河口',
  3: '第二卷 第 3 章 回港',
  4: '第三卷 第 4 章 黎明',
};

const searchGuard = '她将铜钥交给信使。';
const searchBoatman = '她转交船牌。';
const searchMessenger = '她替巡守送信。';
const searchReturn = '她随船到了白塔。';
const searchFuture = '密钥藏在南塔暗格。';
const searchOutline = '白塔的接应留到下一节。';

const storySearchNotes = <int, List<BookStoryEntry>>{
  1: [
    BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '阿青',
      entity: '北门的阿青',
      aliases: ['青姐', 'ＮＯＲＴＨ'],
      property: '交接',
      content: searchGuard,
    ),
    BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '信使乙',
      property: '差事',
      content: searchMessenger,
    ),
    BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '南塔密钥',
      property: '位置',
      content: searchFuture,
      activeChapters: (first: 3, last: null),
    ),
  ],
  2: [
    BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '阿青',
      entity: '河口的阿青',
      aliases: ['船工青'],
      property: '交接',
      content: searchBoatman,
    ),
  ],
  3: [
    BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '阿青',
      entity: '北门的阿青',
      aliases: ['青姐'],
      property: '去向',
      content: searchReturn,
    ),
    BookStoryEntry(
      kind: BookStoryEntryKind.outline,
      subject: '返港提纲',
      content: searchOutline,
    ),
  ],
};

Future<BookWorkBranch> seedStorySearchNotes(
  BookWorkContinuityFixture fixture,
) async {
  var branch = fixture.rescued;
  for (final MapEntry(key: number, value: entries)
      in storySearchNotes.entries) {
    final variants = fixture.variants(number);
    for (final entry in entries) {
      branch = await variants.saveWorkStoryEntry(
        expected: branch,
        chapterId: fixture.at(number).id,
        entry: entry,
        entryDigest: null,
        token: fixture.token,
      );
    }
  }
  return branch;
}

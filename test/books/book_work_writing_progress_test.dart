import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/application/book_work_stage.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/book_work_continuity_fixture.dart';
import '../../test_support/mobile_app_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'the writing chooser finds visible outlines and skips missing chapter bases',
    _verifyWritingNavigator,
  );
}

Future<void> _verifyWritingNavigator() async {
  final app = MobileAppFixture();
  await app.initialize();
  addTearDown(app.dispose);
  final work = await BookWorkContinuityFixture.seed(
    app.services,
    longCatalog: true,
    longCatalogLength: 300,
  );
  final source = work.variants(1);
  final token = work.token;
  const visible = '书信分卷续写计划';
  const future = '末卷才公开的提纲';
  final first = await source.saveWorkStoryEntry(
    expected: work.rescued,
    chapterId: source.chapter.id,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.outline,
      subject: visible,
      content: '核对保留的书信和出发顺序。',
      activeChapters: (first: 3, last: 300),
    ),
    entryDigest: null,
    token: token,
  );
  final branch = await source.saveWorkStoryEntry(
    expected: first,
    chapterId: source.chapter.id,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.outline,
      subject: future,
      content: '末段再交代书信的来源。',
      activeChapters: (first: 280, last: 300),
    ),
    entryDigest: null,
    token: token,
  );
  final reading = await work.reading(branch);
  expect(reading.canOpen(work.at(3)), isFalse);
  expect(
    (await reading.writingOutlines(3, token)).map((item) => item.entry.subject),
    [visible],
  );
  expect(
    (await reading.writingOutlines(
      300,
      token,
    )).map((item) => item.entry.subject),
    unorderedEquals([visible, future]),
  );
  final progress = reading.writingProgress(12);
  expect(progress.counts(), (
    adopted: 1,
    review: 0,
    unwritten: 2,
    unavailable: 9,
  ));
  expect(progress.counts(first: 3, last: 300), (
    adopted: 0,
    review: 0,
    unwritten: 1,
    unavailable: 9,
  ));
  expect(progress.nextRange(3, 300), (first: 12, last: 12, factsFrom: 11));
  expect(progress.nextRange(13, 300), isNull);
  expect(reading.writingProgress(300).nextRange(13, 300), (
    first: 280,
    last: 280,
    factsFrom: 279,
  ));
  final outline = (await reading.writingOutlines(12, token)).single;
  final plan = await BookWorkStagePlan.prepare(
    reading: reading,
    branch: branch,
    outline: outline,
    scope: BookWorkStageScope(
      range: progress.nextRange(3, 300)!,
      dependencies: const {},
      budget: const BookAssistantBudget(),
    ),
    limits: const BookAssistantBudget(),
    checkScope: (_) {},
    token: token,
  );
  expect(plan.chapters.single.number, 12);
  final locked = app.services.books.store.vault;
  await locked.create('writing-navigator-fixture');
  await app.services.books.store.moveToVault(work.book);
  expect(
    (await reading.writingOutlines(12, token)).single.entry.subject,
    visible,
  );
  locked.lock();
  expect(() => reading.writingProgress(12), throwsA(isA<ContentBlocked>()));
  await expectLater(
    reading.writingOutlines(12, token),
    throwsA(anyOf(isA<ContentBlocked>(), isA<VaultLockedException>())),
  );
}

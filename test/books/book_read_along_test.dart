import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_model_authorization.dart';
import 'package:zero_player/features/books/application/book_read_along.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_work_reading.dart';
import 'package:zero_player/features/books/domain/book_continuity_patch.dart';
import 'package:zero_player/features/books/domain/book_story_entry.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';

import '../../test_support/book_chapter_writer_fixture.dart';
import '../../test_support/book_editions_fixture.dart';

const _original = '铜铃已随船沉入海底。';
const _changed = '铜铃被船夫悄悄收起。';
const _line = '铜铃还沉在海底。';
const _fix = '船员们以为铜铃还沉在海底。';
const _later = '清晨，船离港了。\n\n$_line\n\n大家照常扬帆。';
const _reply =
    '{"conflict":true,"reason":"船夫已收起铜铃",'
    '"before":"$_line","after":"$_fix"}';

final class _Story {
  final fixture = ChapterWriterFixture();
  late final variants = BookChapterVariants(
    fixture.app.books,
    fixture.book,
    fixture.chapters.first,
  );
  late final chapter = fixture.chapters[1];
  late BookWorkReading reading;
  late BookReadAlong session;

  Future<void> start({bool facts = true, String body = _later}) async {
    await fixture.init();
    final books = fixture.app.books;
    final token = fixture.token;
    await fixture.save(0, _original);
    final original = await BookReadingSnapshotReader(
      books,
    ).read(fixture.book, variants.chapter, token);
    final anchor = original.chapterAnchor(0, _original.length);
    final branch = await variants.adoptOriginalWorkDraft(
      anchor: anchor,
      draft: _changed,
      name: '失而复得',
      token: token,
      facts: facts
          ? const BookWorkDraftFactChanges(
              added: [
                BookStoryEntry(
                  kind: BookStoryEntryKind.fact,
                  subject: '铜铃',
                  property: '去向',
                  content: '船夫带走了铜铃',
                  checked: true,
                ),
                BookStoryEntry(
                  kind: BookStoryEntryKind.fact,
                  subject: '旧船长',
                  property: '去向',
                  content: '已迁居北岸',
                  checked: true,
                ),
              ],
            )
          : const BookWorkDraftFactChanges(),
    );
    final first = await variants.openWorkVersion(branch.id, branch.head, token);
    reading = BookWorkReading.fromWork(
      variants: variants,
      branch: branch,
      revision: first.revision,
      edition: first.edition,
    );
    expect(reading.canOpen(chapter), isFalse);
    final auth = BookModelAuthorization(
      defaults: books.modelBindings!,
      policy: books.modelSharingPolicy!(),
      store: books.store,
      book: fixture.book,
      selection: anchor,
      checkScope: token.check,
      validateSource: () async => anchor,
    );
    await auth.confirm(
      await auth.inspect(ModelScene.rewrite),
      supervised: false,
    );
    session = BookReadAlong(
      branch: branch.id,
      plan: await auth.inspect(ModelScene.rewrite),
    );
    fixture.reply = _reply;
    await fixture.save(1, body);
  }

  Future<void> load() => reading.includeForReading(
    chapter,
    fixture.token,
    allowDownload: () async => fail('已缓存的原章不应重复下载'),
  );

  Future<BookReadAlongResult> inspect({int index = 1, bool online = true}) =>
      session.inspect(
        reading: reading,
        chapter: fixture.chapters[index],
        token: fixture.token,
        check: (_) {},
        canDispatch: () async => online,
      );

  Future<BookWorkBranch> adopt(BookContinuityPatch patch) =>
      BookChapterVariants(
        fixture.app.books,
        fixture.book,
        chapter,
        readingProof: reading.readingProof(chapter),
      ).adoptWorkDraft(
        branchId: reading.live!.branch,
        edition: reading.live!.revision,
        anchor: patch.anchor,
        draft: patch.replacement,
        token: fixture.token,
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('在线分支只按需核验当前原章，不把旧阅读缓存当成可信底本', () async {
    final f = await BookEditionsFixture.create(serveTargetChapters: true);
    addTearDown(f.close);
    final books = f.services.books;
    final token = CancellationToken();
    final chapters = await books.chapters(f.book, token);
    await books.store.saveBook(f.book, chapters: chapters, favorite: true);
    await books.download(f.book, chapters.first, token);
    final variants = BookChapterVariants(books, f.book, chapters.first);
    final original = await BookReadingSnapshotReader(
      books,
    ).read(f.book, chapters.first, token);
    final branch = await variants.adoptOriginalWorkDraft(
      anchor: original.chapterAnchor(0, original.body.length),
      draft: _changed,
      name: '继续阅读',
      token: token,
    );
    final opened = await variants.openWorkVersion(
      branch.id,
      branch.head,
      token,
    );
    final reading = BookWorkReading.fromWork(
      variants: variants,
      branch: branch,
      revision: opened.revision,
      edition: opened.edition,
    );
    final next = chapters[1];
    await books.store.cacheReading(f.book, next, '没有来源的旧缓存');
    await expectLater(
      reading.includeForReading(next, token, allowDownload: () async => false),
      throwsFormatException,
    );
    expect(f.targetAttempts, {0: 1});
    await reading.includeForReading(
      next,
      token,
      allowDownload: () async => true,
    );
    await reading.includeForReading(
      next,
      token,
      allowDownload: () async => fail('重复下载'),
    );
    expect((await reading.read(next, token)).body, '替代渠道的正文');
    expect(f.targetAttempts, {0: 1, 1: 1});
    expect(reading.canOpen(chapters.last), isFalse);
    expect((await variants.workBranches(token)).single, branch);
  });
  test('随读修正只接受原片段中的唯一原句，拒绝重复、凭空引用和大段扩写', () {
    const text = '😊$_line $_line';
    final source = workDraftChapter('书', '章', '版本', text);
    final passage = source.anchor('章', 0, text.length);
    for (final reply in [_reply, _reply.replaceAll(_line, '原文不存在'), '整章改写稿']) {
      expect(
        () => BookContinuityPatch.decode(reply, source, passage),
        throwsFormatException,
      );
    }
    final single = source.anchor('章', text.lastIndexOf(_line), text.length);
    expect(
      BookContinuityPatch.decode(_reply, source, single)!.anchor.start,
      single.start,
    );
    expect(
      () => BookContinuityPatch.decode(
        _reply.replaceAll(_fix, '铃' * 200),
        source,
        single,
      ),
      throwsFormatException,
    );
    expect(
      findChangedWording(_later, _original, _changed),
      greaterThanOrEqualTo(0),
    );
    expect(findChangedWording('铜铃响了。船员潜到海底。', _original, _changed), -1);
    expect(findChangedWording('船员潜到海底。', _original, _changed), -1);
  });

  test('已采用或无关联章节零请求，新增原章只取命中处，先预览再固定底本', () async {
    final s = _Story();
    final f = s.fixture;
    addTearDown(f.close);
    final body = '$_later${'浪花。' * 500}不应外发的远段';
    await s.start(body: body);
    expect((await s.inspect(index: 0)).matched, isFalse);
    expect((await s.inspect(index: 2)).matched, isFalse);
    expect(f.requests, isEmpty);
    await s.load();
    final result = await s.inspect();
    final patch = result.patch!;
    expect(patch.anchor.quote, _line);
    expect(patch.replacement, _fix);
    expect(f.requests.single, contains('船夫带走了铜铃'));
    expect(f.requests.single, isNot(contains('不应外发的远段')));
    expect((await s.inspect()).patch?.replacement, _fix);
    expect(f.requests, hasLength(1));
    expect((await s.reading.read(s.chapter, f.token)).body, body);
    expect((await s.variants.workBranches(f.token)).single.count, 1);
    await f.save(1, '网站临时更新了正文。');
    final found = <String?>[];
    await s.reading.visitPublicSearchBatch(
      [s.chapter],
      f.token,
      f.token.check,
      (_, text) => found.add(text),
    );
    expect(found, [body]);
    final updated = await s.adopt(patch);
    expect(updated.count, 2);
    final edition = await s.variants.workEdition(
      updated.id,
      updated.head!,
      f.token,
    );
    final text = await s.variants.readWorkChapter(
      edition.changed.last,
      f.token,
    );
    expect(text.original, body);
    expect(text.modified, body.replaceFirst(_line, _fix));
    expect(edition.proofs![s.chapter.id], text.proofFingerprint);
    expect(
      (await s.variants.workEdition(
        updated.id,
        s.reading.live!.revision,
        f.token,
      )).proofs![s.chapter.id],
      isNull,
    );
    await expectLater(s.inspect(), throwsFormatException);
    await expectLater(s.adopt(patch), throwsFormatException);
    expect(f.requests, hasLength(1));
  });

  test('明确的旧情节比远处的人物首次出现更适合核对', () async {
    final s = _Story();
    addTearDown(s.fixture.close);
    await s.start(body: '旧船长说铜铃的来历无人知晓。${'潮声。' * 500}$_later');
    await s.load();
    expect((await s.inspect()).patch?.anchor.quote, _line);
    expect(s.fixture.requests.single, isNot(contains('来历无人知晓')));
    expect(s.fixture.requests.single, isNot(contains('已迁居北岸')));
  });

  test('没有设定时用前文差异触发核对，无冲突的答复可复用，拒绝计费网络', () async {
    final s = _Story();
    addTearDown(s.fixture.close);
    await s.start(facts: false);
    await s.load();
    s.fixture.reply = jsonEncode({'conflict': false});
    await expectLater(s.inspect(online: false), throwsFormatException);
    expect(s.fixture.requests, isEmpty);
    expect(await s.inspect(), (matched: true, patch: null));
    expect(await s.inspect(), (matched: true, patch: null));
    expect(s.fixture.requests.single, contains(_changed));
    expect((await s.variants.workBranches(s.fixture.token)).single.count, 1);
  });

  test('错误响应不写入分支，也不会在翻页时反复计费', () async {
    final s = _Story();
    addTearDown(s.fixture.close);
    await s.start();
    await s.load();
    s.fixture.reply = _reply.replaceAll(_line, '无从定位的句子。');
    await expectLater(s.inspect(), throwsFormatException);
    await expectLater(s.inspect(), throwsFormatException);
    expect(s.fixture.requests, hasLength(1));
    expect((await s.variants.workBranches(s.fixture.token)).single.count, 1);
  });

  test('外发授权撤回后，原先确认的随读设置不能再请求', () async {
    final s = _Story();
    addTearDown(s.fixture.close);
    await s.start();
    await s.load();
    await s.fixture.app.externalSharingPolicy.setConsent(
      s.session.plan.target!,
      false,
    );
    await expectLater(s.inspect(), throwsFormatException);
    expect(s.fixture.requests, isEmpty);
  });

  testWidgets(
    '在分支中翻到后来缓存的章节，开启随读修正并对照采用',
    verifyReadAlong,
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
  testWidgets(
    '仅离线模式可以读新缓存，不沿用联网随读设置',
    (tester) => verifyReadAlong(tester, offline: true),
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );
}

Future<void> verifyReadAlong(
  WidgetTester tester, {
  bool offline = false,
}) async {
  final s = _Story();
  final f = s.fixture;
  await tester.runAsync(() async {
    await s.start();
    // Avoid the emulator's first-use immersive mode tutorial taking focus.
    await f.app.books.store.write(
      readerPreferencesKey,
      const ReaderPreferences(immersive: false).toJson(),
    );
  });
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(f.close);
  });
  Future<void> waitFor(Finder finder) async {
    final notices = <String>{};
    for (var i = 0; i < 400 && finder.evaluate().isEmpty; i++) {
      for (final bar in tester.widgetList<SnackBar>(find.byType(SnackBar))) {
        if (bar.content case Text(:final data?)) notices.add(data);
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 8)),
      );
      await tester.pump(const Duration(milliseconds: 24));
    }
    if (finder.evaluate().isEmpty) {
      final visible = tester
          .widgetList<Text>(find.byType(Text))
          .map((w) => w.data)
          .join(' / ');
      fail(
        '找不到 $finder · ${tester.binding.lifecycleState} $notices / $visible',
      );
    }
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> tap(Finder finder) async {
    await waitFor(finder);
    if (finder.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(finder.first);
    }
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(finder.hitTestable().first);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
  }

  await tester.pumpWidget(
    MaterialApp(
      home: BookReaderPage(
        repository: f.app.books,
        book: f.book,
        initial: s.chapter,
        chapters: s.reading.chapters,
        workReading: s.reading,
        offlineChapterIds: offline ? {s.chapter.id} : null,
        readAlong: offline ? s.session : null,
      ),
    ),
  );
  final view = find.byType(ReaderViewport);
  await waitFor(view);
  expect(tester.widget<ReaderViewport>(view).text, contains(_line));
  expect(f.requests, isEmpty);
  await tap(find.byTooltip('本章衔接'));
  if (offline) {
    await waitFor(find.text('默认查阅本章。可选择截至本章的范围核对前因。'));
    expect(find.text('开启随读修正'), findsNothing);
    expect(find.text('随读修正设置'), findsNothing);
    expect(f.requests, isEmpty);
    return;
  }
  await tap(find.text('开启随读修正'));
  await tap(find.text('本次开启'));
  await waitFor(find.textContaining('查看修正稿'));
  expect(tester.widget<ReaderViewport>(view).text, contains(_line));
  await tap(find.byTooltip('本章衔接'));
  await tap(find.text('对照修正稿'));
  await waitFor(find.text('对照随读修正'));
  expect(find.text(_fix), findsOneWidget);
  await tap(find.text('采用到当前分支'));
  await waitFor(
    find.byWidgetPredicate((w) => w is ReaderViewport && w.text.contains(_fix)),
  );
  expect(f.requests, hasLength(1));
  expect(tester.takeException(), isNull);
}

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/domain/book_chapter_writing.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';

import '../../test_support/book_chapter_writer_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ChapterWriterFixture f;
  setUp(() async {
    f = ChapterWriterFixture();
    await f.init();
  });
  tearDown(() => f.close());

  test('补章使用两侧离线原文，保存与删除只影响创作稿', () async {
    final gap = f.chapters[1];
    final session = await f.writer.prepare(ChapterWritingMode.gap, gap.id);
    final result = await session.generateLocal('承接来信');
    expect(f.local.single, contains('海面风平浪静'));
    expect(f.local.single, contains('船队进入海湾'));
    expect(f.local.single, contains('承接来信'));
    final draft = await session.save(gap.title, result);
    expect((await f.writer.list()).single.id, draft.id);
    final store = f.app.books.store;
    expect(await store.savedText(f.book), {
      f.chapters.first.id,
      f.chapters.last.id,
    });
    expect(
      (await store.entry(f.book))!.chapters.map((e) => e.id),
      f.chapters.map((e) => e.id),
    );
    await expectLater(session.save(gap.title, result), throwsFormatException);
    await f.writer.remove(draft);
    expect(await f.writer.list(), isEmpty);
  });

  test('章节生成使用改写模型，授权和预览不发送，发送内容与所见一致', () async {
    final session = await f.writer.prepare(
      ChapterWritingMode.gap,
      f.chapters[1].id,
    );
    final auth = session.authorization;
    final before = await auth.inspect(ModelScene.rewrite);
    await auth.confirm(before, supervised: false);
    final plan = await auth.inspect(ModelScene.rewrite);
    expect(session.supports(plan), isTrue);
    final selection = session.open(plan);
    final draft = await selection.preview('加入一封来信', f.token);
    expect(draft.request.jsonBody, contains('海面风平浪静'));
    expect(draft.request.jsonBody, contains('船队进入海湾'));
    expect(draft.request.jsonBody, contains('第2章'));
    expect(f.requests, isEmpty);
    final response = await selection.execute(draft, f.token);
    expect(f.requests, [draft.request.jsonBody]);
    expect(response.result.text, '信纸上画着一艘帆船。');
    final next = await selection.preview('改用第三人称', f.token);
    await f.save(2, '船只改变了航向。');
    await expectLater(selection.execute(next, f.token), throwsFormatException);
    expect(f.requests, hasLength(1));
  });

  test('补全与续写隔离缓存，仅读取指定章节尾部并尊重字符边界', () async {
    final id = f.chapters.first.id;
    await f.save(0, '开头🙂${'海' * 2999}');
    for (final mode in [ChapterWritingMode.finish, ChapterWritingMode.next]) {
      final session = await f.writer.prepare(mode, id);
      expect(session.prompt.primary.quote, '海' * 2999);
      await session.generateLocal('写一封信');
      expect(f.local.last, contains(mode.direction));
      expect(f.local.last, isNot(contains('船队进入海湾')));
    }
    expect(f.local, hasLength(2));
  });

  test('缺章补下载或被过滤后不允许沿用旧稿', () async {
    final id = f.chapters[1].id;
    final session = await f.writer.prepare(ChapterWritingMode.gap, id);
    final store = f.app.books.store;
    final key = 'books_download_blocked:${f.book.id}';
    await store.writeBookValue(f.book, key, {id: 'blocked'});
    await expectLater(session.generateLocal('写一封信'), throwsFormatException);
    expect(f.local, isEmpty);
    await store.writeBookValue(f.book, key, {});
    await f.save(1, '真实章节');
    await expectLater(session.save('第2章', '草稿'), throwsFormatException);
    expect(await f.writer.list(), isEmpty);
  });
}

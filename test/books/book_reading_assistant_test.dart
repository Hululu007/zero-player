import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/book_chapter_translation.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_whole_translation.dart';
import 'package:zero_player/features/books/application/book_work_trial_context.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_prompt_template.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart';
import 'package:zero_player/features/supervision/domain/supervision_rules.dart';

import '../../test_support/book_assistant_fixture.dart';
import '../../test_support/book_fixture_source.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'identical local work is joined, cached and resumed with the same prompt ID',
    _resume,
  );
  test(
    'a late response after access changes is discarded before storage',
    _revoke,
  );
  test(
    'custom instructions are checked before dispatch, on return and on cache read',
    _checkRenderedPromptPolicy,
  );
  test(
    'decoded directions are checked before storage and when reading the cache',
    _checkTrialDirectionPolicy,
  );
  test(
    'chapter translation reuses aligned blocks after pause and restart',
    _resumeChapter,
  );
  test(
    'whole-book translation freezes each chapter source before dispatch',
    _wholeBook,
  );
  test(
    'whole-book translation starts two chapters, preserves order and resumes after a network pause',
    _parallelWholeBook,
  );
  test(
    'local limits persist, cap new attempts, and leave completed blocks reusable',
    _configuredLimits,
  );
}

Future<void> _configuredLimits() async {
  final fixture = await _AssistantFixture.create();
  addTearDown(fixture.close);
  final (book, chapter) = await _saveVerifiedChapter(
    fixture,
    'First text\n\nSecond text',
  );
  final calls = <BookAssistantPrompt>[];
  final provider = FakeBookAssistantProvider((prompt, token) async {
    token.check();
    calls.add(prompt);
    return '译文 ${prompt.quote}';
  });
  final assistant = BookReadingAssistant(provider);
  const language = '英语';
  final estimate =
      await BookChapterTranslation(fixture.services.books, assistant).estimate(
        book: book,
        chapters: [chapter],
        language: language,
        token: CancellationToken(),
        check: () {},
      );
  expect(estimate, (requests: 2, characters: 25));
  expect(calls, isEmpty);
  await assistant.setUsageLimits(
    fixture.services.books.store,
    const BookAssistantBudget(requests: 3, characters: 12),
    () {},
  );
  Future<List<BookTranslationBlock>> run() =>
      BookChapterTranslation(fixture.services.books, assistant)
          .run(
            book: book,
            chapter: chapter,
            language: language,
            token: CancellationToken(),
            allowed: () => true,
            canDispatch: () async => true,
          )
          .toList();
  await expectLater(run(), throwsFormatException);
  expect(calls.map((prompt) => prompt.quote), ['First text']);
  await fixture.restart();
  final saved = await assistant.usage(fixture.services.books.store);
  expect(saved.requests, 1);
  expect(saved.characters, 12);
  expect(saved.budget.characters, 12);
  await expectLater(
    assistant.setUsageLimits(
      fixture.services.books.store,
      const BookAssistantBudget(requests: 13, characters: 100),
      () {},
    ),
    throwsFormatException,
  );
  await assistant.setUsageLimits(
    fixture.services.books.store,
    const BookAssistantBudget(requests: 2, characters: 25),
    () {},
  );
  expect(await run(), hasLength(2));
  expect(calls.map((prompt) => prompt.quote), ['First text', 'Second text']);
  expect(await run(), hasLength(2));
  expect(calls, hasLength(2));
}

Future<void> _wholeBook() async {
  final fixture = await _AssistantFixture.create();
  addTearDown(fixture.close);
  final (book, first) = await _saveVerifiedChapter(fixture, '第一章正文。');
  final second = BookChapter('第二章', book.uri.replace(path: '/second'));
  final catalog = [first, second];
  final books = fixture.services.books;
  await books.store.saveBook(book, chapters: catalog, favorite: true);
  final calls = <String>[];
  final staleStarted = Completer<void>();
  final releaseStale = Completer<void>();
  final provider = FakeBookAssistantProvider((prompt, token) async {
    token.check();
    calls.add(prompt.quote);
    if (prompt.quote == '第二章旧正文。') {
      staleStarted.complete();
      await releaseStale.future;
      token.check();
    }
    return '译文 ${prompt.quote}';
  });
  Stream<BookTranslationProgress> run() {
    final repository = fixture.services.books;
    final work = BookWholeTranslation(
      repository,
      BookChapterTranslation(repository, BookReadingAssistant(provider)),
    );
    return work.run(
      book: book,
      catalog: catalog,
      language: '简体中文',
      token: CancellationToken(),
      allowed: () => true,
      canDispatch: () async => true,
    );
  }

  await expectLater(run().toList(), throwsFormatException);
  expect(calls, isEmpty);
  final proof = await books.downloadGuard.capture(book, second, book, second);
  Future<void> saveSecond(String text) => books.store.saveProvenText(
    book,
    second,
    text,
    proof,
    () => books.downloadGuard.validate(proof),
  );
  await saveSecond('第二章旧正文。');
  await expectLater(() async {
    await for (final result in run()) {
      expect(result.chapterCount, 2);
      expect(result.chapterIndex, 0);
      try {
        await staleStarted.future.timeout(const Duration(seconds: 5));
        await saveSecond('第二章新正文。');
      } finally {
        releaseStale.complete();
      }
    }
  }(), throwsFormatException);
  expect(calls, unorderedEquals(['第一章正文。', '第二章旧正文。']));
  await fixture.restart();
  final completed = await run().toList();
  expect(completed.map((item) => item.chapter.id), [first.id, second.id]);
  expect(completed.map((item) => item.block.translated), [
    '译文 第一章正文。',
    '译文 第二章新正文。',
  ]);
  expect(calls, unorderedEquals(['第一章正文。', '第二章旧正文。', '第二章新正文。']));
}

Future<void> _parallelWholeBook() async {
  final fixture = await _AssistantFixture.create();
  addTearDown(fixture.close);
  final (book, first) = await _saveVerifiedChapter(fixture, '第一段。');
  final books = fixture.services.books;
  final catalog = [
    first,
    BookChapter('第二章', book.uri.replace(path: '/parallel-second')),
    BookChapter('第三章', book.uri.replace(path: '/parallel-third')),
  ];
  await books.store.saveBook(book, chapters: catalog, favorite: true);
  for (final (chapter, text) in [(catalog[1], '第二段。'), (catalog[2], '第三段。')]) {
    final proof = await books.downloadGuard.capture(
      book,
      chapter,
      book,
      chapter,
    );
    await books.store.saveProvenText(
      book,
      chapter,
      text,
      proof,
      () => books.downloadGuard.validate(proof),
    );
  }
  final bothStarted = Completer<void>();
  final firstDone = Completer<void>();
  final secondDone = Completer<void>();
  final calls = <String>[];
  final template = BookPromptTemplate(
    purpose: BookAssistantPurpose.translation,
    name: '整书样例',
    placement: BookPromptPlacement.prepend,
    instructions: '保留人物称呼。',
  );
  final provider = FakeBookAssistantProvider((prompt, token) async {
    expect(prompt.template, endsWith(template.id));
    expect(prompt.renderedPrompt, startsWith(template.instructions));
    calls.add(prompt.quote);
    if (calls.length == 2) bothStarted.complete();
    if (prompt.quote == '第一段。') await firstDone.future;
    if (prompt.quote == '第二段。') await secondDone.future;
    token.check();
    return '译文 ${prompt.quote}';
  });
  final work = BookWholeTranslation(
    books,
    BookChapterTranslation(books, BookReadingAssistant(provider)),
  );
  var metered = false;
  Stream<BookTranslationProgress> run() => work.run(
    book: book,
    catalog: catalog,
    language: '简体中文',
    token: CancellationToken(),
    allowed: () => true,
    canDispatch: () async => !metered,
    promptTemplate: template,
  );
  final shown = <int>[];
  final paused = expectLater(
    run().forEach((item) => shown.add(item.chapterIndex)),
    throwsFormatException,
  );
  try {
    await bothStarted.future.timeout(const Duration(seconds: 5));
    expect(calls, unorderedEquals(['第一段。', '第二段。']));
    expect(shown, isEmpty);
    metered = true;
    secondDone.complete();
    await Future<void>.delayed(Duration.zero);
    expect(shown, isEmpty);
  } finally {
    firstDone.complete();
    if (!secondDone.isCompleted) secondDone.complete();
  }
  await paused;
  expect(shown, [0, 1]);
  expect(calls, hasLength(2));
  metered = false;
  final complete = await run().toList();
  expect(complete.map((item) => item.chapterIndex), [0, 1, 2]);
  expect(complete.map((item) => item.block.translated), [
    '译文 第一段。',
    '译文 第二段。',
    '译文 第三段。',
  ]);
  expect(calls.last, '第三段。');
  expect(calls, hasLength(3));
}

Future<void> _resumeChapter() async {
  final fixture = await _AssistantFixture.create();
  addTearDown(fixture.close);
  final first = 'a' * 3999;
  final (book, chapter) = await _saveVerifiedChapter(
    fixture,
    '$first😊尾\n\n后段。',
  );
  final prompts = <BookAssistantPrompt>[];
  final provider = FakeBookAssistantProvider((prompt, token) async {
    token.check();
    prompts.add(prompt);
    return '译文 ${prompts.length}';
  });
  const budget = BookAssistantBudget(requests: 3, characters: 6000);
  var metered = false;
  Stream<BookTranslationBlock> run(CancellationToken token) =>
      BookChapterTranslation(
        fixture.services.books,
        BookReadingAssistant(provider, budget: budget),
      ).run(
        book: book,
        chapter: chapter,
        language: '简体中文',
        token: token,
        allowed: () => true,
        canDispatch: () async => !metered,
      );

  final token = CancellationToken();
  final firstBlocks = <BookTranslationBlock>[];
  await expectLater(() async {
    await for (final block in run(token)) {
      firstBlocks.add(block);
      token.cancel();
    }
  }(), throwsA(isA<RequestCancelled>()));
  expect(firstBlocks.single.original.quote, first);
  expect(firstBlocks.single.total, 3);
  expect(prompts, hasLength(1));

  await fixture.restart();
  metered = true;
  await expectLater(
    run(CancellationToken()).toList(),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('计费网络'),
      ),
    ),
  );
  expect(prompts, hasLength(1));
  metered = false;
  final completed = await run(CancellationToken()).toList();
  expect(prompts.map((prompt) => prompt.quote), [first, '😊尾', '后段。']);
  expect(completed.map((block) => block.translated), ['译文 1', '译文 2', '译文 3']);
  expect(completed[1].original.start, 3999);
  expect(completed[1].original.end, 4002);
  expect(
    completed[1].original.paragraphId,
    completed.first.original.paragraphId,
  );
  expect(
    completed[2].original.paragraphId,
    isNot(completed.first.original.paragraphId),
  );
  metered = true;
  expect(
    (await run(CancellationToken()).toList()).map((b) => b.translated),
    completed.map((b) => b.translated),
  );
  expect(prompts, hasLength(3));
}

Future<void> _checkTrialDirectionPolicy() async {
  final fixture = await _AssistantFixture.create();
  addTearDown(fixture.close);
  const prohibited = '港口口令';
  final response =
      '[{"title":"$prohibited","impact":"改走陆路。","direction":"转向步行。"},'
      '{"title":"等待","impact":"信使推迟出发。","direction":"保留现有位置。"}]';
  final escaped = response.replaceFirst(
    prohibited,
    r'\u6e2f\u53e3\u53e3\u4ee4',
  );
  const purpose = BookAssistantPurpose.creativeDirections;
  final calls = <BookAssistantPrompt>[];
  final assistant = BookReadingAssistant(
    FakeBookAssistantProvider((prompt, _) async {
      calls.add(prompt);
      return escaped;
    }),
    purposes: const {purpose},
  );
  final material = BookWorkTrialContext.select(
    (notes: [], withoutNotes: 1),
    first: 1,
    through: 1,
    chapterIds: {'one'},
  );
  Future<BookAssistantResult> run({required bool allowed}) => fixture.run(
    assistant,
    purpose,
    '给出两个方向',
    storyContext: material,
    additionalCheck: (text) => allowed || !text.contains(prohibited),
  );
  await expectLater(run(allowed: false), throwsA(isA<ContentBlocked>()));
  final rows = await fixture.services.db.rows(
    "SELECT value FROM app_meta WHERE key GLOB 'books_assistant:*'",
  );
  expect(rows.single['value'], contains('"status":"pending"'));
  expect(rows.single['value'], isNot(contains('"result"')));
  expect((await run(allowed: true)).text, escaped);
  expect(calls.map((prompt) => prompt.id).toSet(), hasLength(1));
  await expectLater(run(allowed: false), throwsA(isA<ContentBlocked>()));
  expect(calls, hasLength(2));
}

Future<(Book, BookChapter)> _saveVerifiedChapter(
  _AssistantFixture fixture,
  String text,
) async {
  final books = fixture.services.books;
  await fixture.services.settings.load();
  await fixture.services.supervision.load();
  final source = bookFixtureSource('chapter-assistant.example');
  await books.importSources([source]);
  await books.saveSource(source, {'enabled': true});
  final book = Book(
    source.id,
    BookKind.text,
    '译文样书',
    '',
    source.endpoint.resolve('/book'),
  );
  final chapter = BookChapter('第一章', source.endpoint.resolve('/chapter'));
  await books.store.saveBook(book, chapters: [chapter], favorite: true);
  final proof = await books.downloadGuard.capture(book, chapter, book, chapter);
  await books.store.saveProvenText(
    book,
    chapter,
    text,
    proof,
    () => books.downloadGuard.validate(proof),
  );
  return (book, chapter);
}

Future<void> _resume() async {
  final fixture = await _AssistantFixture.create();
  addTearDown(fixture.close);
  final entered = Completer<BookAssistantPrompt>();
  final release = Completer<String>();
  final requests = <BookAssistantPrompt>[];
  final provider = FakeBookAssistantProvider((prompt, _) {
    requests.add(prompt);
    if (prompt.purpose == BookAssistantPurpose.question) {
      if (requests.length == 2) throw const FormatException('Fixture paused');
      return Future.value('这句写的是两个人走向河边。');
    }
    entered.complete(prompt);
    return release.future;
  });
  const budget = BookAssistantBudget(requests: 3, characters: 500);
  final assistant = BookReadingAssistant(provider, budget: budget);
  final one = fixture.run(assistant, BookAssistantPurpose.translation, '简体中文');
  await entered.future;
  final two = fixture.run(assistant, BookAssistantPurpose.translation, '简体中文');
  release.complete('他们一起走向河边。');
  expect((await one).text, '他们一起走向河边。');
  expect((await two).text, '他们一起走向河边。');
  expect(requests, hasLength(1));

  await expectLater(
    fixture.run(assistant, BookAssistantPurpose.question, '他们去了哪里？'),
    throwsFormatException,
  );
  await fixture.restart();
  final reopened = BookReadingAssistant(provider, budget: budget);
  expect(
    (await fixture.run(
      reopened,
      BookAssistantPurpose.translation,
      '简体中文',
    )).text,
    '他们一起走向河边。',
  );
  expect(requests, hasLength(2));
  final answer = await fixture.run(
    reopened,
    BookAssistantPurpose.question,
    '他们去了哪里？',
  );
  expect(answer.citation, fixture.selection);
  expect(requests, hasLength(3));
  expect(requests[1].id, requests[2].id);
  expect(requests[1].template, 'selection-v1');
  await expectLater(
    fixture.run(reopened, BookAssistantPurpose.question, '还发生了什么？'),
    throwsA(
      isA<FormatException>().having(
        (e) => e.message,
        'message',
        contains('用量上限'),
      ),
    ),
  );
  expect(requests, hasLength(3));
}

Future<void> _revoke() async {
  final fixture = await _AssistantFixture.create();
  addTearDown(fixture.close);
  var calls = 0;
  final provider = FakeBookAssistantProvider((prompt, _) async {
    calls++;
    if (calls == 1) fixture.allowed = false;
    return calls == 1 ? '被撤销的合成回复' : '重新确认后的回复';
  });
  final assistant = BookReadingAssistant(provider);
  await expectLater(
    fixture.run(assistant, BookAssistantPurpose.question, '地点？'),
    throwsA(isA<ContentBlocked>()),
  );
  final rows = await fixture.services.db.rows(
    "SELECT value FROM app_meta WHERE key GLOB 'books_assistant:*'",
  );
  expect(rows, hasLength(1));
  expect(rows.single['value'], isNot(contains('被撤销的合成回复')));
  fixture.allowed = true;
  expect(
    (await fixture.run(assistant, BookAssistantPurpose.question, '地点？')).text,
    '重新确认后的回复',
  );
  expect(calls, 2);
}

Future<void> _checkRenderedPromptPolicy() async {
  final fixture = await _AssistantFixture.create();
  addTearDown(fixture.close);
  const instruction = '仅在当前许可下使用这项提示。';
  final version = BookPromptTemplate(
    purpose: BookAssistantPurpose.question,
    name: '提示许可夹具',
    placement: BookPromptPlacement.append,
    instructions: instruction,
  );
  var permitted = false;
  var calls = 0;
  final assistant = BookReadingAssistant(
    FakeBookAssistantProvider((prompt, token) async {
      expect(prompt.renderedPrompt, endsWith(instruction));
      if (++calls == 1) permitted = false;
      return calls == 1 ? '迟到的测试回答' : '当前许可下的回答';
    }),
  );
  final store = fixture.services.books.store;
  Future<BookAssistantResult> run() => fixture.run(
    assistant,
    BookAssistantPurpose.question,
    '地点？',
    promptTemplate: version,
    additionalCheck: (text) => permitted || !text.contains(instruction),
  );
  await expectLater(run(), throwsA(isA<ContentBlocked>()));
  expect(calls, 0);
  expect((await assistant.usage(store)).requests, 0);
  permitted = true;
  await expectLater(run(), throwsA(isA<ContentBlocked>()));
  final rows = await store.db.rows(
    "SELECT value FROM app_meta WHERE key GLOB 'books_assistant:*'",
  );
  expect(rows.single['value'], isNot(contains('迟到的测试回答')));
  permitted = true;
  expect((await run()).text, '当前许可下的回答');
  permitted = false;
  await expectLater(run(), throwsA(isA<ContentBlocked>()));
  expect(calls, 2);
}

final class _AssistantFixture {
  _AssistantFixture(this.root) {
    services = _newServices();
  }
  final Directory root;
  late AppServices services;
  bool allowed = true;
  final book = Book(
    'fixture',
    BookKind.text,
    '河边故事',
    '',
    Uri.parse('https://novel.example/book'),
  );
  final selection = VersionChapter(
    baseId: 'fixture',
    chapterId: 'one',
    revision: '1',
    displayPolicyVersion: '1',
    paragraphs: [const VersionParagraph('one', 'They went to the river.')],
  ).anchor('one', 0, 23);

  static Future<_AssistantFixture> create() async => _AssistantFixture(
    await Directory.systemTemp.createTemp('reader-assistant-'),
  );

  AppServices _newServices() =>
      AppServices.scoped(root, AppDatabase(File('${root.path}/test.sqlite')));

  Future<BookAssistantResult> run(
    BookReadingAssistant assistant,
    BookAssistantPurpose purpose,
    String input, {
    BookPromptTemplate? promptTemplate,
    BookWorkTrialContext? storyContext,
    bool Function(String)? additionalCheck,
  }) => assistant.run(
    store: services.books.store,
    book: book,
    selection: selection,
    purpose: purpose,
    input: input,
    promptTemplate: promptTemplate,
    storyContext: storyContext,
    token: CancellationToken(),
    check: (text) {
      if (!allowed || additionalCheck?.call(text) == false) {
        throw const ContentBlocked();
      }
    },
    validateSource: () async {},
  );

  Future<void> restart() async {
    await services.close();
    services = _newServices();
  }

  Future<void> close() async {
    await services.close();
    await root.delete(recursive: true);
  }
}

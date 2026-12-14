import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/book_adopted_translations.dart';
import 'package:zero_player/features/books/application/book_configured_chapter_translation.dart';
import 'package:zero_player/features/books/application/book_model_authorization.dart';
import 'package:zero_player/features/books/application/book_prompt_templates.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/book_translation_glossary.dart';
import 'package:zero_player/features/books/application/book_translation_tasks.dart';
import 'package:zero_player/features/books/application/book_whole_translation.dart';
import 'package:zero_player/features/books/data/book_reading_cleanup.dart';
import 'package:zero_player/features/books/data/books_repository.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_prompt_template.dart';
import 'package:zero_player/features/books/domain/book_translation_dependencies.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';

import '../../test_support/book_assistant_fixture.dart';
import '../../test_support/book_fixture_source.dart';
import '../../test_support/model_service_fixture.dart';

part 'book_configured_whole_translation_cases.dart';
part 'book_configured_translation_dependency_cases.dart';
part 'book_configured_translation_terminology_cases.dart';
part 'book_configured_whole_adoption_cases.dart';

final _origin = bookFixtureSource('configured-chapter.example');
final _book = Book(
  _origin.id,
  BookKind.text,
  '批任务样书',
  '',
  _origin.endpoint.resolve('/book'),
);
final _chapter = BookChapter('第一章', _origin.endpoint.resolve('/chapter'));
const _text = '港口的船队。🙂\n\n守卫望向船队。🙂\n\n船队进入海湾。';
const _target = '英语';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'chapter budget reviews a prefix and metered use reads only saved replies',
    _budgetAndMetered,
  );
  test(
    'a partially finished chapter resumes after database reopen with its frozen recipe',
    _interrupted,
  );
  test(
    'repository shutdown drains a running chapter and preserves its pending request',
    _shutdown,
  );
  test(
    'the whole scope shares its budget, runs independent chapters together and reopens earlier results',
    _wholeBudget,
  );
  test(
    'missing chapters, catalog reorder and a changed later chapter cannot authorize a stale whole request',
    _wholeScopeChanges,
  );
  test(
    'dependent chapters wait, include reviewed excerpts in the budget, and reopen with their frozen recipe',
    _dependentChaptersResume,
  );
  test(
    'a changed dependency discards an in-flight reply and rejects stale tasks',
    _changedTranslationPredecessor,
  );
  test(
    'a 100-chapter dependency plan respects the reviewed request window',
    _largeTranslationDependencyPlan,
    timeout: const Timeout(Duration(minutes: 2)),
  );
  test(
    'terminology review uses completed chapters and the frozen glossary',
    _reviewFrozenTerminology,
  );
  test(
    'terminology review fails closed for changed or missing saved replies',
    _reviewMissingTranslation,
  );
  test(
    'a completed chapter can be adopted and keep its proofreading on repeat',
    _adoptSavedWholeChapter,
  );
  test(
    'adoption refuses changed task, reply, consent and source and rolls back on cancellation',
    _guardSavedWholeAdoption,
  );
}

Future<void> _shutdown() async {
  final root = await _temporaryLibrary();
  final entered = Completer<void>();
  final lateReply = Completer<String>();
  var cancelledByRepository = false;
  final assistant = BookConfiguredAssistant(
    completeLocally: (_, _, token) {
      token.listen(() => cancelledByRepository = true);
      entered.complete();
      return lateReply.future;
    },
  );
  final first = await _Fixture.open(root, assistant);
  final plan = await first.grant();
  final draft = await first.scope.preview(plan, _target, CancellationToken());
  final running = expectLater(
    first.run(draft),
    throwsA(isA<RequestCancelled>()),
  );
  await entered.future.timeout(const Duration(seconds: 6));
  await first.app.close().timeout(const Duration(seconds: 8));
  await running;
  expect(cancelledByRepository, isTrue);
  lateReply.complete(chatCompletionFixture('迟到的译文'));

  final reopened = await _Fixture.open(root, assistant, existing: true);
  final saved = (await reopened.saved()).single;
  expect(saved.completed, isFalse);
  final approved = await reopened.scope.authorization.inspect(
    ModelScene.translation,
  );
  final retry = await reopened.scope.preview(
    approved,
    _target,
    CancellationToken(),
    previous: saved,
  );
  expect(retry.newRequests.first.$2.state, BookConfiguredRequestState.pending);
}

Future<void> _budgetAndMetered() async {
  final root = await _temporaryLibrary();
  final sent = <String>[];
  final assistant = BookConfiguredAssistant(
    completeLocally: (request, _, _) async {
      sent.add(request.jsonBody);
      return chatCompletionFixture('已翻译第 ${sent.length} 段');
    },
  );
  final fixture = await _Fixture.open(root, assistant);
  final plan = await fixture.grant();
  final scope = fixture.scope;
  await scope.setLimits(
    plan,
    const BookAssistantBudget(requests: 1),
    CancellationToken(),
  );
  final draft = await scope.preview(plan, _target, CancellationToken());
  expect(draft.remaining.requests, 3);
  expect(draft.approvedBlocks, 1);
  expect(draft.complete, isFalse);
  expect(draft.newRequests.single.$2.request.completionTokens, 4096);
  expect(draft.newRequests.single.$2.request.jsonBody, contains('港口的船队。🙂'));
  expect(
    draft.newRequests.single.$2.request.jsonBody,
    isNot(contains(fixtureModelSecret)),
  );
  expect(await fixture.saved(), isEmpty);
  expect(sent, isEmpty);
  final visible = <BookTranslationProgress>[];
  expect(await fixture.run(draft, report: visible.add), isFalse);
  expect(sent, [draft.newRequests.single.$2.request.jsonBody]);
  final task = (await fixture.saved()).single;
  expect(task.configured, isTrue);
  expect(task.completed, isFalse);
  expect(task.displayVersion, scope.displayVersion);

  var retry = await scope.preview(
    plan,
    _target,
    CancellationToken(),
    previous: task,
  );
  expect(retry.newRequests, isEmpty);
  expect(retry.approvedBlocks, 1);
  visible.clear();
  expect(await fixture.run(retry, report: visible.add, metered: true), isFalse);
  expect(visible.single.block.translated, '已翻译第 1 段');
  expect(sent, hasLength(1));

  await scope.setLimits(
    plan,
    const BookAssistantBudget(requests: 3),
    CancellationToken(),
  );
  retry = await scope.preview(
    plan,
    _target,
    CancellationToken(),
    previous: task,
  );
  expect(retry.newRequests, hasLength(2));
  expect(retry.complete, isTrue);
  await expectLater(fixture.run(retry, metered: true), throwsFormatException);
  expect(sent, hasLength(1));
  expect((await scope.usage(plan)).requests, 1);
}

Future<void> _interrupted() async {
  final root = await _temporaryLibrary();
  final sent = <(String, String)>[];
  final second = Completer<void>();
  final lateReply = Completer<String>();
  final assistant = BookConfiguredAssistant(
    completeLocally: (request, id, token) async {
      token.check();
      sent.add((id, request.jsonBody));
      if (sent.length == 2) {
        second.complete();
        return lateReply.future;
      }
      return chatCompletionFixture('Aligned translation ${sent.length}.');
    },
  );
  final first = await _Fixture.open(root, assistant);
  final plan = await first.grant();
  await first.saveRecipe('保留初版指令', 'first fleet');
  final preview = await first.scope.preview(plan, _target, CancellationToken());
  final owner = CancellationToken();
  final running = expectLater(
    first.run(preview, token: owner),
    throwsA(isA<RequestCancelled>()),
  );
  await second.future.timeout(const Duration(seconds: 6));
  owner.cancel();
  await running;
  lateReply.complete(chatCompletionFixture('Late result'));
  final saved = (await first.saved()).single;
  expect(saved.completed, isFalse);
  await first.close();

  final reopened = await _Fixture.open(root, assistant, existing: true);
  final approved = await reopened.scope.authorization.inspect(
    ModelScene.translation,
  );
  expect(approved.permission, ExternalSharingDecision.allowed);
  await reopened.saveRecipe('新版指令', 'new fleet');
  final resumed = await reopened.scope.preview(
    approved,
    _target,
    CancellationToken(),
    previous: (await reopened.saved()).single,
  );
  expect(resumed.newRequests.map((item) => item.$1), [1, 2]);
  final retry = resumed.newRequests.first.$2;
  expect(retry.state, BookConfiguredRequestState.pending);
  expect(retry.request.jsonBody, sent[1].$2);
  expect(retry.request.jsonBody, contains('保留初版指令'));
  expect(retry.request.jsonBody, contains('first fleet'));
  final report = <BookTranslationProgress>[];
  expect(await reopened.run(resumed, report: report.add), isTrue);
  expect(sent, hasLength(4));
  expect(sent[2], sent[1]);
  expect(report.map((item) => item.block.index), [0, 1, 2]);
  expect(report.map((item) => item.block.translated), [
    'Aligned translation 1.',
    'Aligned translation 3.',
    'Aligned translation 4.',
  ]);
  final completed = (await reopened.saved()).single;
  expect(completed.id, saved.id);
  expect(completed.completed, isTrue);
  final allSaved = await reopened.scope.preview(
    approved,
    _target,
    CancellationToken(),
    previous: completed,
  );
  expect(allSaved.newRequests, isEmpty);
  expect(await reopened.run(allSaved, metered: true), isTrue);
  expect(sent, hasLength(4));
  await reopened.adopt(report);
  await reopened.books.readingCleanup.save([
    const ReadingCleanupRule(text: '港口', replacement: '码头'),
  ]);
  await expectLater(
    reopened.scope.preview(
      approved,
      _target,
      CancellationToken(),
      previous: completed,
    ),
    throwsFormatException,
  );
  expect(sent, hasLength(4));
}

Future<Directory> _temporaryLibrary() async {
  final root = await Directory.systemTemp.createTemp('configured-chapter-');
  addTearDown(() => root.delete(recursive: true));
  return root;
}

final class _Fixture {
  _Fixture(this.app, this.source, this.scope);
  final AppServices app;
  final BookReadingSnapshot source;
  final BookConfiguredChapterTranslation scope;
  BooksRepository get books => app.books;
  bool _closed = false;

  static Future<_Fixture> open(
    Directory root,
    BookConfiguredAssistant assistant, {
    bool existing = false,
  }) async {
    final db = AppDatabase(File('${root.path}/reader.sqlite'));
    final app = AppServices.scoped(
      root,
      db,
      configuredBookAssistant: assistant,
    );
    addTearDown(app.close);
    await app.settings.load();
    await app.supervision.load();
    await app.externalSharingPolicy.load();
    final books = app.books;
    final models = fixtureModelStore(db);
    final defaults = ModelSceneBindings(models);
    if (!existing) {
      await _saveSource(books);
      final model = await saveFixtureModel(
        models,
        label: '章节模型夹具',
        endpoint: Uri.https('chapter-model.example', '/compat/v1'),
      );
      await defaults.assign(
        scene: ModelScene.translation,
        previous: await defaults.load(() {}),
        mode: ModelBindingMode.service,
        service: model,
        check: () {},
      );
    }
    final reader = CancellationToken();
    final snapshot = await BookReadingSnapshotReader(
      books,
    ).read(_book, _chapter, reader);
    final fixture = _Fixture(
      app,
      snapshot,
      BookConfiguredChapterTranslation(
        books: books,
        book: _book,
        chapter: _chapter,
        source: snapshot,
        reader: reader,
        allowed: () => true,
        defaults: defaults,
        policy: app.externalSharingPolicy,
        assistant: assistant,
      ),
    );
    addTearDown(fixture.close);
    return fixture;
  }

  static Future<void> _saveSource(BooksRepository books) async {
    await books.importSources([_origin]);
    await books.saveSource(_origin, {'enabled': true});
    await books.store.saveBook(_book, chapters: [_chapter], favorite: true);
    final evidence = await books.downloadGuard.capture(
      _book,
      _chapter,
      _book,
      _chapter,
    );
    final lease = books.downloadGuard.lease();
    await books.store.saveProvenText(
      _book,
      _chapter,
      _text,
      evidence,
      () => books.downloadGuard.validate(evidence, expected: lease),
    );
  }

  Future<BookModelPreflight> grant() async {
    final before = await scope.authorization.inspect(ModelScene.translation);
    await scope.authorization.confirm(before, supervised: false);
    return scope.authorization.inspect(ModelScene.translation);
  }

  Future<List<BookTranslationTask>> saved() =>
      BookTranslationTasks(books.store).list(_book, () {});

  Future<bool> run(
    ConfiguredChapterDraft draft, {
    CancellationToken? token,
    bool metered = false,
    void Function(BookTranslationProgress)? report,
  }) => scope.run(
    draft,
    token ?? CancellationToken(),
    canDispatch: () async => !metered,
    report: report ?? (_) {},
    started: (_) {},
  );

  Future<void> saveRecipe(String instructions, String term) async {
    const purpose = BookAssistantPurpose.translation;
    final template = BookPromptTemplates.forBook(books.store, _book);
    await template.save(
      template: BookPromptTemplate(
        purpose: purpose,
        name: instructions,
        placement: BookPromptPlacement.append,
        instructions: instructions,
      ),
      previous: await template.load(purpose, () {}),
      check: () {},
    );
    final glossary = BookTranslationGlossary(books.store);
    await glossary.save(
      book: _book,
      previous: await glossary.load(_book, () {}),
      terms: [
        BookGlossaryTerm(source: '船队', language: _target, translation: term),
      ],
      check: () {},
    );
  }

  Future<void> adopt(List<BookTranslationProgress> report) async {
    final adopted = BookAdoptedTranslations(books);
    await adopted.adopt(
      book: _book,
      chapter: _chapter,
      snapshot: source,
      language: _target,
      translated: report.map((item) => item.block).toList(),
      check: () {},
    );
    final available = await adopted.load(_book, _chapter, source.body, () {});
    expect(
      available.single.blocks.map((item) => item.text),
      report.map((item) => item.block.translated),
    );
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    scope.reader.cancel();
    await app.close();
  }
}

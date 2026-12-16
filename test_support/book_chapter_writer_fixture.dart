import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/book_chapter_writer.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';

import 'book_assistant_fixture.dart';
import 'book_fixture_source.dart';
import 'model_service_fixture.dart';
import 'verified_temp_directory.dart';

final class ChapterWriterFixture {
  final source = bookFixtureSource('chapter-writing.example');
  late final book = Book(
    source.id,
    BookKind.text,
    '海湾记事',
    '',
    source.endpoint.resolve('/book'),
  );
  late final chapters = [
    for (var i = 1; i <= 3; i++)
      BookChapter('第$i章', source.endpoint.resolve('/chapter/$i')),
  ];
  final local = <String>[], requests = <String>[];
  String reply = '信纸上画着一艘帆船。';
  final token = CancellationToken();
  late final AppServices app;
  late final writer = BookChapterWriter(app.books, book, token, () => true);
  late final VerifiedTempDirectory temp;
  Future<void> init() async {
    temp = await VerifiedTempDirectory.create('chapter-writing-');
    final db = AppDatabase.memory();
    app = AppServices.scoped(
      temp.directory,
      db,
      bookReadingAssistant: BookReadingAssistant(
        FakeBookAssistantProvider((prompt, _) async {
          local.add(prompt.renderedPrompt!);
          return '潮水带来了第一封信。';
        }),
      ),
      configuredBookAssistant: BookConfiguredAssistant(
        completeLocally: (request, _, _) async {
          requests.add(request.jsonBody);
          return chatCompletionFixture(reply);
        },
      ),
    );
    await app.settings.load();
    await app.supervision.load();
    await app.externalSharingPolicy.load();
    final books = app.books;
    await books.importSources([source]);
    await books.saveSource(source, {'enabled': true});
    await books.store.saveBook(book, chapters: chapters, favorite: true);
    await save(0, '海面风平浪静。');
    await save(2, '船队进入海湾。');
    final models = fixtureModelStore(db);
    final defaults = ModelSceneBindings(models);
    final model = await saveFixtureModel(
      models,
      label: '章节创作',
      endpoint: Uri.https('chapter-model.example', '/compat/v1'),
    );
    await defaults.assign(
      scene: ModelScene.rewrite,
      previous: await defaults.load(() {}),
      mode: ModelBindingMode.service,
      service: model,
      check: () {},
    );
  }

  Future<void> save(int index, String text) async {
    final books = app.books;
    final chapter = chapters[index];
    final evidence = await books.downloadGuard.capture(
      book,
      chapter,
      book,
      chapter,
    );
    final lease = books.downloadGuard.lease();
    await books.store.saveProvenText(
      book,
      chapter,
      text,
      evidence,
      () => books.downloadGuard.validate(evidence, expected: lease),
    );
  }

  Future<void> close() async {
    token.cancel();
    await app.close();
    await temp.delete();
  }
}

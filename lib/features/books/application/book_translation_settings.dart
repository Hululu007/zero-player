import '../../settings/data/model_scene_bindings.dart';
import '../../settings/data/model_service_store.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_adopted_translation.dart';
import '../domain/book_assistant.dart';
import 'book_prompt_templates.dart';
import 'book_text_model_request.dart';
import 'book_translation_glossary.dart';

typedef ConfiguredChapterProvider = ({String id, String label});

const configuredTranslationScenes = [
  ModelScene.translation,
  ModelScene.onlineTranslation,
];
const _onlineProviderPrefix = 'online-model-';

ModelScene translationSceneForProvider(String providerId) =>
    providerId.startsWith(_onlineProviderPrefix)
    ? ModelScene.onlineTranslation
    : ModelScene.translation;

ConfiguredChapterProvider? configuredTranslationProvider(
  ModelBindingResolution? binding, {
  bool allowMissingKey = false,
}) {
  final status = binding?.status;
  final service = binding?.service;
  final signature = binding?.choice.signature;
  if ((status != ModelBindingStatus.configured &&
          !(allowMissingKey && status == ModelBindingStatus.keyMissing)) ||
      BookTextModelRequest.versionFor(service?.protocol) == null ||
      signature == null) {
    return null;
  }
  final prefix = service!.protocol == ModelServiceProtocol.azureTranslator
      ? _onlineProviderPrefix
      : 'model-';
  return (id: '$prefix$signature', label: service.label);
}

Future<ChapterTranslationSettings?> currentChapterTranslationSettings(
  BooksRepository books,
  Book book,
  void Function() check, {
  ModelScene scene = ModelScene.translation,
}) async {
  const purpose = BookAssistantPurpose.translation;
  if (book.kind != BookKind.text || book.sourceId == 'local') return null;
  final store = books.store;
  final defaults = books.modelBindings;
  final private = await store.isPrivateBook(book.id);
  check();
  final binding =
      defaults != null &&
          books.configuredAssistant != null &&
          books.modelSharingPolicy != null &&
          !private
      ? await defaults.forBook(store, book).resolve(scene, check)
      : null;
  final configured = configuredTranslationProvider(
    binding,
    allowMissingKey: true,
  );
  final assistant = books.readingAssistant;
  final local = assistant?.supports(purpose) == true ? assistant : null;
  final template = scene == ModelScene.onlineTranslation
      ? null
      : configured == null && local != null
      ? await local.activeTemplate(store, book, purpose, check)
      : await BookPromptTemplates.forBook(
          store,
          book,
        ).effective(purpose, check);
  final glossary = await BookTranslationGlossary(store).load(book, check);
  check();
  return chapterTranslationSettings(
    configured?.id ??
        (scene == ModelScene.translation ? local?.provider.id : null) ??
        '',
    glossary.revision,
    template?.id,
  );
}

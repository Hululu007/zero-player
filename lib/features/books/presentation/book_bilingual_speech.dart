import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../settings/data/model_service_store.dart';
import '../application/book_chapter_translation.dart';
import '../application/book_configured_speech.dart';
import '../application/book_model_authorization.dart';
import '../application/book_reading_snapshot.dart';
import '../application/book_speech_background.dart';
import '../application/book_speech_request.dart';
import '../application/book_whole_translation.dart';
import '../application/reader_local_speech.dart';
import '../application/reader_offline_speech.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import '../domain/book_text_version.dart';
import 'book_configured_speech_dialog.dart';
import 'book_translated_speech_page.dart';
import 'reader_style.dart';

typedef BilingualSourceProof =
    Future<String> Function(CancellationToken active, void Function() check);

final class BookBilingualSpeech {
  const BookBilingualSpeech({
    required this.books,
    required this.book,
    required this.lifetime,
    required this.style,
    required this.accessChanges,
    required this.canDispatch,
  });

  final BooksRepository books;
  final Book book;
  final CancellationToken lifetime;
  final ReaderPreferences style;
  final Listenable accessChanges;
  final Future<bool> Function() canDispatch;

  Future<void> readTranslation(
    BuildContext dialog,
    BookTranslationProgress progress,
    List<BookTranslationBlock> blocks,
    ReaderOfflineSpeech Function() createSpeech,
    bool Function() allowed,
  ) {
    final frozen = List<BookTranslationBlock>.unmodifiable(blocks);
    final chapter = progress.chapter;
    return show(
      dialog,
      chapter,
      [
        for (final block in frozen)
          (original: block.original.quote, translated: block.translated),
      ],
      createSpeech,
      allowed,
      versionTextDigest(
        jsonEncode([
          'translation',
          chapter.id,
          for (final block in frozen)
            [
              block.original.displayVersion,
              block.original.paragraphId,
              block.original.start,
              block.original.end,
              block.translated,
            ],
        ]),
      ),
      (active, check) async {
        final snapshot = await BookReadingSnapshotReader(
          books,
        ).read(book, chapter, active);
        check();
        for (final block in frozen) {
          snapshot.locate(block.original);
        }
        return snapshot.chapter.displayVersion;
      },
    );
  }

  Future<BilingualSpeechChapterTurn?> show(
    BuildContext dialog,
    BookChapter chapter,
    List<BilingualSpeechBlock> blocks,
    ReaderOfflineSpeech Function() createSpeech,
    bool Function() allowed,
    String edition,
    BilingualSourceProof validateSource, {
    int initialBlock = 0,
    BilingualSpeechNeighbors? neighbors,
    BilingualSpeechResume? resume,
    Future<void> Function(CancellationToken)? validateLocal,
    PrepareReaderSpeechDeparture? prepareDeparture,
  }) async {
    final private = books.store.vault.isPrivate(book.id);
    final cache = private ? null : books.readerLocalSpeech;
    final speech = books.configuredSpeech;
    bool visible() =>
        dialog.mounted &&
        !lifetime.isCancelled &&
        allowed() &&
        blocks.every(
          (block) =>
              books.policy.textAllowed(block.original) &&
              books.policy.textAllowed(block.translated),
        );
    final protocol = !private && book.sourceId != 'local' && speech != null
        ? await configuredBookSpeechProtocol(books, book, lifetime, visible)
        : null;
    if (!dialog.mounted || !visible()) return null;
    return showBookTranslatedSpeech(
      dialog,
      title: chapter.title,
      blocks: blocks,
      initialBlock: initialBlock,
      neighbors: neighbors,
      resume: resume,
      validateLocal: validateLocal,
      prepareDeparture: prepareDeparture,
      prepareLocalCache: Platform.isAndroid && cache != null
          ? prepareBookCachedLocalSpeech(cache, books, book, edition)
          : null,
      createSpeech: createSpeech,
      style: style,
      allowed: visible,
      accessChanges: accessChanges,
      localSpeech: cache == null
          ? null
          : (
              label: cache.provider.voice.label,
              prepare: (allowed) =>
                  prepareBookLocalSpeech(cache, books, book, edition, allowed),
            ),
      modelSpeech: protocol != null && speech != null
          ? (
              maxParts: speech.budget.requests,
              maxChunkLength: ConfiguredSpeechSelection.chunkLengthFor(
                protocol,
              ),
              prepare: (context, text, label, current, owner) =>
                  _prepareModelSpeech(
                    context,
                    chapter,
                    (text: text, label: label, edition: edition),
                    validateSource,
                    current,
                    owner,
                    speech,
                  ),
            )
          : null,
    );
  }

  Future<ConfiguredSpeechPlayback?> _prepareModelSpeech(
    BuildContext dialog,
    BookChapter chapter,
    ({String text, String label, String edition}) scope,
    BilingualSourceProof validateSource,
    bool Function() current,
    CancellationToken owner,
    BookConfiguredSpeech speech,
  ) async {
    final defaults = books.modelBindings;
    final policy = books.modelSharingPolicy;
    if (defaults == null || policy == null) return null;
    bool allowed() =>
        current() &&
        !lifetime.isCancelled &&
        !books.store.vault.isPrivate(book.id) &&
        books.policy.textAllowed(scope.text);
    void check() {
      owner.check();
      if (!allowed()) throw const RequestCancelled();
      books.requireBook(book, chapter);
    }

    Future<T> work<T>(Future<T> Function() action) => withLinkedCancellation(
      lifetime,
      owner,
      (active) => books.runChapterModelWork(active, (_) => action()),
    );

    Future<String> proof() => withLinkedCancellation(
      lifetime,
      owner,
      (active) => validateSource(active, check),
    );
    check();
    final expected = await work(proof);
    if (!dialog.mounted || !allowed()) return null;
    final authorization = BookModelAuthorization.alignedSpeech(
      defaults: defaults,
      policy: policy(),
      store: books.store,
      book: book,
      speechText: (
        text: scope.text,
        displayVersion: versionTextDigest(
          jsonEncode([scope.edition, expected]),
        ),
      ),
      checkScope: check,
      runWithinScope: work,
      validateSource: () async {
        if (await proof() != expected) {
          throw const FormatException('正文显示版本已变化，请重新选择朗读范围');
        }
      },
    );
    return prepareBookConfiguredSpeech(
      dialog,
      speech: speech,
      authorization: authorization,
      chapter: chapter.title,
      selectionLabel: scope.label,
      changes: accessChanges,
      allowed: allowed,
      textAllowed: books.policy.textAllowed,
      canDispatch: canDispatch,
      owner: owner,
    );
  }
}

Future<ModelServiceProtocol?> configuredBookSpeechProtocol(
  BooksRepository books,
  Book book,
  CancellationToken lifetime,
  bool Function() current,
) async {
  final settings = books.modelBindings;
  if (settings == null || books.configuredSpeech == null) return null;
  try {
    return await books.runChapterModelWork(lifetime, (active) async {
      final binding = await settings.forBook(books.store, book).resolve(
        ModelScene.speech,
        () {
          active.check();
          if (!current()) throw const RequestCancelled();
        },
      );
      final protocol = binding.service?.protocol;
      return binding.status == ModelBindingStatus.configured &&
              BookSpeechRequest.versionFor(protocol) != null
          ? protocol
          : null;
    });
  } on Exception {
    return null;
  }
}

PrepareReaderSpeechClip prepareBookLocalSpeech(
  ReaderLocalSpeechCache cache,
  BooksRepository books,
  Book book,
  String version,
  bool Function() allowed,
) =>
    (sentence, job) => cache.obtain(
      book: book,
      displayVersion: version,
      sentence: sentence,
      token: job,
      check: () {
        if (!allowed() || !books.policy.textAllowed(sentence)) {
          throw const RequestCancelled();
        }
      },
    );

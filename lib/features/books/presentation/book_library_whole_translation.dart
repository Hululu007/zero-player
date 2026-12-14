import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/platform/platform_services.dart';
import '../application/book_configured_chapter_translation.dart';
import '../application/book_reading_snapshot.dart';
import '../application/book_translation_tasks.dart';
import '../data/books_repository.dart';
import '../domain/book.dart';
import 'book_bilingual_speech.dart';
import 'book_chapter_translation_dialog.dart';
import 'book_configured_translation_flow.dart';
import 'book_translation_task_list.dart';
import 'reader_style.dart';

const translateDownloadedBookLabel = '翻译整本已下载作品';

bool canInspectDownloadedBook(BooksRepository books, Book book) =>
    !books.closing &&
    book.kind == BookKind.text &&
    book.sourceId != 'local' &&
    BookConfiguredChapterTranslation.available(books) &&
    !books.store.vault.isPrivate(book.id) &&
    books.bookAllowed(book);

bool hasDownloadedCatalog(List<BookChapter> catalog, Set<String> saved) =>
    catalog.isNotEmpty &&
    saved.length >= catalog.length &&
    catalog.every((chapter) => saved.contains(chapter.id));

Future<void> showLibraryWholeTranslation(
  BuildContext context, {
  required BooksRepository books,
  required Book book,
  required PlatformServices platform,
  BookTranslationTask? previous,
}) async {
  if (!canInspectDownloadedBook(books, book)) return;
  final origin = ModalRoute.of(context);
  await showDialog<void>(
    context: context,
    barrierColor: Colors.transparent,
    builder: (_) => _LibraryWholeTranslation(
      books: books,
      book: book,
      platform: platform,
      previous: previous,
      originActive: () => context.mounted && origin?.isActive != false,
    ),
  );
}

final class _LibraryWholeTranslation extends StatefulWidget {
  const _LibraryWholeTranslation({
    required this.books,
    required this.book,
    required this.platform,
    required this.previous,
    required this.originActive,
  });

  final BooksRepository books;
  final Book book;
  final PlatformServices platform;
  final BookTranslationTask? previous;
  final bool Function() originActive;

  @override
  State<_LibraryWholeTranslation> createState() =>
      _LibraryWholeTranslationState();
}

final class _LibraryWholeTranslationState
    extends State<_LibraryWholeTranslation> {
  final _lifetime = CancellationToken();
  BooksRepository get _books => widget.books;
  late final _changes = Listenable.merge([
    _books.policy,
    _books.moduleChanges,
    _books.sourceRiskChanges,
    _books.readingCleanup,
    _books.store.vault,
  ]);
  ModalRoute<void>? _route;
  String? _message;
  bool _checking = true;

  bool _allowed() =>
      mounted &&
      _route?.isActive != false &&
      !_lifetime.isCancelled &&
      widget.originActive() &&
      canInspectDownloadedBook(_books, widget.book);

  @override
  void initState() {
    super.initState();
    _changes.addListener(_accessChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _route = ModalRoute.of<void>(context);
      unawaited(_open());
    });
  }

  void _accessChanged() {
    if (_allowed()) return;
    _lifetime.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) => _close());
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _close() {
    final route = _route;
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      route.navigator?.pop();
    } else {
      route.navigator?.removeRoute(route);
    }
  }

  Future<(BookConfiguredChapterTranslation, BookConfiguredWholeTranslation)>
  _prepare() => _books.runChapterModelWork(_lifetime, (active) async {
    void check() {
      active.check();
      if (!_allowed()) throw const RequestCancelled();
    }

    final book = widget.book;
    check();
    await _books.store.vault.ensureLoaded();
    check();
    final entry = await _books.store.entry(book);
    check();
    if (entry == null || entry.chapters.isEmpty) {
      throw const FormatException('请先保存完整目录，再翻译整书');
    }
    final catalog = List<BookChapter>.unmodifiable(entry.chapters);
    await BookConfiguredWholeTranslation.inspectCatalog(
      _books,
      entry.book,
      catalog,
      active,
      _allowed,
    );
    final chapter = catalog.first;
    final source = await BookReadingSnapshotReader(
      _books,
    ).read(entry.book, chapter, active);
    check();
    final scope = BookConfiguredChapterTranslation(
      books: _books,
      book: entry.book,
      chapter: chapter,
      source: source,
      reader: _lifetime,
      allowed: _allowed,
      defaults: _books.modelBindings!,
      policy: _books.modelSharingPolicy!(),
      assistant: _books.configuredAssistant!,
    );
    return (scope, BookConfiguredWholeTranslation(scope, catalog));
  });

  Future<void> _open() async {
    try {
      final (scope, whole) = await _prepare();
      if (!mounted || !_allowed()) return;
      setState(() => _checking = false);
      await showConfiguredBookTranslation(
        context,
        scope: scope,
        whole: whole,
        accessChanges: _changes,
        canDispatch: _canDispatch,
        previous: widget.previous,
        speech: _speech,
      );
    } on RequestCancelled {
      return;
    } on MissingWholeTranslationChapters catch (missing) {
      if (mounted && _allowed()) {
        setState(() => _checking = false);
        await showMissingTranslationChapters(
          context,
          missing.chapters,
          allowed: _allowed,
          changes: _changes,
          returnLabel: '返回补下载',
        );
      }
    } on FormatException catch (error) {
      if (_allowed()) setState(() => _message = error.message);
    } on Exception {
      if (_allowed()) setState(() => _message = '暂时无法检查本书的离线章节');
    } finally {
      if (_message == null || !_allowed()) _close();
    }
  }

  Future<bool> _canDispatch() => canDispatchBookModelWork(
    widget.platform,
    () =>
        _allowed() &&
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
            AppLifecycleState.resumed,
  );

  ReadAlignedSpeech? _speech(bool Function() current, Listenable changes) {
    final createSpeech = _books.readerSpeech;
    if (createSpeech == null) return null;
    return (dialog, progress, blocks) async {
      var style = const ReaderPreferences();
      try {
        final raw = await _books.runChapterModelWork(
          _lifetime,
          (_) => _books.store.read(readerPreferencesKey),
        );
        if (raw is Map) style = ReaderPreferences.fromJson(raw);
      } on RequestCancelled {
        return;
      } on Exception {
        // A damaged reader preference record can be reset in the reader.
      }
      if (!dialog.mounted || !current()) return;
      await BookBilingualSpeech(
        books: _books,
        book: widget.book,
        lifetime: _lifetime,
        style: style,
        accessChanges: changes,
        canDispatch: _canDispatch,
      ).readTranslation(dialog, progress, blocks, createSpeech, current);
    };
  }

  @override
  void dispose() {
    _changes.removeListener(_accessChanged);
    _lifetime.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final message = _message;
    if (!_checking && message == null) return const SizedBox.shrink();
    return AlertDialog(
      title: const Text('核对离线章节'),
      content: message == null
          ? const LinearProgressIndicator()
          : Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(message == null ? '取消' : '返回'),
        ),
      ],
    );
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../../core/network/cancellation_token.dart';
import '../../../core/network/request_scheduler.dart';
import '../../../core/network/document_client.dart';
import '../../../core/network/source_certificate.dart';
import 'book_certificate_dialog.dart';
import '../../../core/platform/platform_services.dart';
import '../../../core/platform/foreground_workload.dart';
import '../../../core/platform/protected_book_export.dart';
import '../../settings/data/model_scene_bindings.dart';
import '../../settings/presentation/model_scene_bindings_page.dart';
import '../application/book_reading_snapshot.dart';
import '../application/book_question_search.dart';
import '../application/book_adopted_translations.dart';
import '../application/book_speech_background.dart';
import '../application/book_reading_assistant.dart';
import '../application/book_model_authorization.dart';
import '../application/book_my_memory_request.dart';
import '../application/book_my_memory_translation.dart';
import '../application/book_configured_speech.dart';
import '../application/book_configured_chapter_translation.dart';
import '../application/book_prompt_templates.dart';
import '../application/book_chapter_summary.dart';
import '../application/book_summary_overview.dart';
import '../application/book_summary_source.dart';
import '../application/book_summary_synthesis.dart';
import '../application/book_chapter_translation.dart';
import '../application/book_translation_glossary.dart';
import '../application/book_translation_settings.dart';
import '../application/book_translation_tasks.dart';
import '../application/book_whole_translation.dart';
import '../application/book_chapter_variants.dart';
import '../application/book_work_outline_plan.dart';
import '../application/book_work_reading.dart';
import '../application/book_read_along.dart';
import '../application/book_work_stage.dart';
import '../application/book_work_stage_repair.dart';
import '../application/book_work_stage_task_open.dart';
import '../application/book_work_stage_tasks.dart';
import '../application/book_work_trial_context.dart';
import '../application/reader_preloader.dart';
import '../application/reader_offline_speech.dart';
import '../application/reader_local_speech.dart';
import '../application/legado_online_speech.dart';
import '../data/legado/legado_speech_engine.dart';
import 'book_online_voice_dialog.dart';
import 'reader_cleanup_sheet.dart';
import '../data/books_repository.dart';
import 'legado_browser.dart';
import '../data/book_catalog_rebuild.dart';
import '../data/book_creative_drafts.dart';
import '../data/book_store.dart';
import '../data/local_book_library.dart';
import '../data/book_vault.dart';
import '../data/reading_marks_store.dart';
import '../data/book_chapter_pages.dart';
import '../data/book_chapter_policy.dart';
import '../../supervision/domain/supervision_rules.dart';
import 'book_text_policy_dialog.dart';
import '../data/book_mixed_content.dart';
import '../domain/book.dart';
import '../domain/book_adopted_translation.dart' show AdoptedChapterTranslation;
import '../domain/book_assistant.dart';
import '../domain/book_continuity_patch.dart';
import '../domain/book_prompt_template.dart';
import '../domain/book_question_answer.dart';
import '../domain/book_story_candidate.dart';
import '../domain/book_story_entry.dart';
import '../domain/book_text_version.dart';
import '../domain/book_work_trial_direction.dart';
import '../domain/reading_mark.dart';
import 'reading_mark_tools.dart';
import 'book_ai_workbench_page.dart';
import 'book_chapter_writing_page.dart';
import 'book_creative_dialog.dart';
import 'book_work_trial_dialog.dart';
import 'book_work_trial_directions.dart';
import 'book_work_stage_flow.dart';
import 'book_chapter_version_dialog.dart';
import 'book_export_format_dialog.dart';
import 'book_chapter_translation_dialog.dart';
import 'book_adopted_translation_flow.dart';
import 'book_adopted_translations_dialog.dart' show ReadAdoptedTranslationAloud;
import 'book_translation_navigation.dart';
import 'book_chapter_summary_dialog.dart';
import 'book_summary_overview_dialog.dart';
import 'book_glossary_dialog.dart';
import 'book_translation_task_list.dart';
import 'book_translated_speech_page.dart';
import 'book_assistant_dialog.dart';
import 'book_configured_request_dialog.dart';
import 'book_question_scope_dialog.dart';
import 'book_question_search_page.dart';
import 'book_configured_speech_dialog.dart';
import 'book_bilingual_speech.dart';
import 'book_configured_translation_flow.dart';
import 'book_model_preflight_dialog.dart';
import 'book_my_memory_dialog.dart';
import 'book_prompt_templates_page.dart';
import 'reader_pagination.dart';
import 'reader_input.dart' hide ReaderTapZones;
import 'reader_automation.dart';
import 'reader_style.dart';
import 'reader_speech_controls.dart';
import 'reader_speech_cache_dialog.dart';
import 'reader_system_ui.dart';
import 'reader_safe_area.dart';
import 'book_image_chapter.dart';
import 'book_page_route.dart';
import 'book_vault_gate.dart';

part 'reader_tools.dart';
part 'text_reader_marks.dart';
part 'text_reader_excerpt.dart';
part 'text_reader_original_creative.dart';
part 'text_reader_models.dart';
part 'text_reader_configured_translation.dart';
part 'text_reader_speech.dart';
part 'text_reader_speech_chapters.dart';
part 'text_reader_model_speech.dart';
part 'text_reader_summary.dart';
part 'text_reader_summary_model.dart';
part 'text_reader_branches.dart';
part 'text_reader_translation.dart';
part 'text_reader_adopted_translation.dart';
part 'text_reader_translation_navigation.dart';
part 'text_reader_bilingual_speech.dart';
part 'text_reader_local_export.dart';
part 'reader_session.dart';
part 'reader_neighbors.dart';
part 'text_reader_work_edition.dart';
part 'text_reader_work_continuity.dart';
part 'text_reader_read_along.dart';
part 'text_reader_work_stage.dart';
part 'text_reader_work_story_candidates.dart';
part 'text_reader_recovered_edit.dart';
part 'text_reader_work_trial.dart';
part 'text_reader_ai_workbench.dart';
part 'text_reader_question_chapters.dart';
part 'text_reader_ai_writing.dart';
part 'text_reader_work_outline.dart';
part 'reader_controls.dart';

final class BookReaderPage extends StatefulWidget {
  const BookReaderPage({
    super.key,
    required this.repository,
    required this.book,
    required this.chapters,
    required this.initial,
    this.platform,
    this.offlineChapterIds,
    this.initialLocation,
    this.temporaryCertificate,
    this.initialTranslation,
    this.workReading,
    this.readAlong,
    this.cacheAsRead = false,
    this.configureReadAlong = false,
    this.initialWorkOffset,
    this.openAiWorkbench = false,
    this.continuingAiRewrite = false,
    this.continuingAiWritingThrough,
  });
  final BooksRepository repository;
  final Book book;
  final List<BookChapter> chapters;
  final BookChapter initial;
  final PlatformServices? platform;
  // The snapshot filters the picker only. Each actual read rechecks local data.
  final Set<String>? offlineChapterIds;
  final BookLocation? initialLocation;
  bool get offlineOnly => offlineChapterIds != null;
  final SourceCertificateFailure? temporaryCertificate;
  final BookTranslationTask? initialTranslation;
  final BookWorkReading? workReading;
  final BookReadAlong? readAlong;
  final bool cacheAsRead;
  final bool configureReadAlong;
  final int? initialWorkOffset;
  final bool openAiWorkbench, continuingAiRewrite;
  final int? continuingAiWritingThrough;

  @override
  State<BookReaderPage> createState() => _BookReaderPageState();
}

final class _BookReaderPageState extends State<BookReaderPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late BookChapter _chapter = widget.initial;
  late List<BookChapter> _chapters = widget.chapters;
  List<BookChapter>? _storedCatalog;
  late final _systemUi = ReaderSystemUi(widget.platform);
  GlobalKey<ReaderViewportState> _viewport = GlobalKey();
  GlobalKey<BookImageChapterState> _imageViewport = GlobalKey();
  final _paperFocus = FocusNode(debugLabel: '阅读正文');
  final _contentsFocus = FocusNode(debugLabel: '章节目录');
  final _progress = ValueNotifier<ReaderProgress>(readerProgress(0));
  CancellationToken? _token;
  late SourceCertificateFailure? _temporaryCertificate =
      widget.temporaryCertificate;
  SourceCertificateFailure? _certificateError;
  CancellationToken? _endToken;
  CancellationToken? _activeWorkTrial;
  late BookReadAlong? _readAlong = widget.readAlong;
  CancellationToken? _checkingContinuity;
  BookContinuityPatch? _continuityPatch;
  String? _continuityStatus;
  late bool _cacheAsRead = widget.cacheAsRead;
  bool _configureAfterAdoption = false;
  Timer? _saveTimer, _clock;
  final _minute = ValueNotifier<DateTime>(DateTime.now());
  late final _releaseReading = ForegroundWorkload.instance.beginReading();
  final _neighbors = <BookChapter, String>{};
  late final _preloader = ReaderPreloader((chapter, token) async {
    final text = await withRequestPriority(
      RequestPriority.background,
      () => _books.readText(widget.book, chapter, token),
    );
    await _prepareNeighbor(chapter, token, text);
  });
  bool _foreground = true;
  bool _resumeAutomation = false;
  RebuiltPositions? _positions;
  bool _restoringPosition = false;
  String? _lastSavedChapter;
  ReaderProgress? _lastSavedProgress;
  late final _automation = ReaderAutomation(this, _advanceAutomatically);
  bool _autoRunning = false;
  bool _preferencesLoaded = false;
  bool _configuring = false;
  ConfiguredChapterProvider? _chapterTranslationProvider;
  int _chapterBindingGeneration = 0;
  ReaderPreferences _style = const ReaderPreferences();
  ReaderProgress? _retryPosition;
  bool _retryLastImage = false;
  TextRange? _highlight;
  ReaderOfflineSpeech? _speech;
  late final VoidCallback _speechChangeListener = _speechChanged;
  late final VoidCallback _speechAccessListener = _speechAccessChanged;
  TextRange? _lastSpoken;
  CancellationToken? _speechOwner;
  bool Function()? _speechAllowed;
  ReaderSpeechMode? _speechChapterMode;
  ConfiguredSpeechOptions? _speechVoiceOptions;
  _ModelSpeechContinuation? _nextModelSpeech;
  CancellationToken? _speechChapterHandoff;
  String _sourceStatus = '', _selection = '', _text = '';
  String? _workProvenance;
  bool _selecting = false;
  final _selectionLength = ValueNotifier<int>(0);
  List<ReadingMark> _textMarks = const [];
  String? _markDigest;
  final _editionMarkDigests = <ReadingMarkOrigin, String>{};
  late final _textMarkStore = _marksStorage(_marksAllowed);
  List<Uri> _images = const [];
  Map<Uri, Document> _imageResponses = const {};
  List<BookChapterSegment>? _mixedSegments;
  Book? _imageBook;
  BookChapter? _imageSourceChapter;
  String _chapterQuery = '', _findQuery = '';
  bool _reverse = false, _controls = false, _loading = true;
  bool _checkingEnd = false;
  String? _error;
  ChapterContentBlocked? _blockedChapter;
  double? _seeking;

  void _setReadingMarks(List<ReadingMark> marks) =>
      setState(() => _textMarks = marks);

  BooksRepository get _books => widget.repository;
  int get _index => _chapters.indexOf(_chapter);
  bool get _ready =>
      !_loading && _error == null && (_text.isNotEmpty || _images.isNotEmpty);

  void _changeAutomation(bool running) => setState(() {
    _autoRunning = running;
    if (running) _controls = false;
  });

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _foreground =
        (WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed) ==
        AppLifecycleState.resumed;
    _releaseReading;
    _books.readingCleanup.addListener(_policyChanged);
    _books.store.vault.addListener(_policyChanged);
    _books.policy.addListener(_policyChanged);
    _books.sourceRiskChanges.addListener(_policyChanged);
    unawaited(_refreshChapterTranslationProvider());
    unawaited(_start());
    _syncClock();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    _foreground = foreground;
    _syncClock();
    if (_foreground) {
      _schedulePreload();
      if (_preferencesLoaded && ModalRoute.of(context)?.isCurrent == true) {
        _systemUi.apply(_style.immersive);
      }
      _restoreAutomation();
    } else {
      _activeWorkTrial?.cancel();
      _checkingContinuity?.cancel();
      _speechChapterHandoff?.cancel();
      unawaited(_speech?.stopOwned(_speechOwner));
      _preloader.cancel();
      _resumeAutomation = _autoRunning;
      _stopAutomation(preserveResume: true);
      _saveTimer?.cancel();
      _saveTimer = null;
      _savePosition();
    }
  }

  Future<void> _start() async {
    try {
      await _books.readingCleanup.load();
      final data = await _books.store.read(readerPreferencesKey);
      if (data is Map && mounted) {
        var style = ReaderPreferences.fromJson(data);
        if (!await _books.readerFonts.ensure(style.family)) {
          style = style.copyWith(family: 'system');
        }
        if (mounted) setState(() => _style = style);
      }
    } on Exception {
      // A damaged preference record can be replaced in the style panel.
    }
    if (mounted) {
      _preferencesLoaded = true;
      _syncClock();
      _systemUi.apply(_style.immersive);
    }
    if (mounted && _token == null) {
      await _openInitialChapter();
      if (mounted && widget.configureReadAlong && _workContinuityReady) {
        await _configureReadAlong();
      }
      _scheduleInitialAiWorkbench();
      if (widget.initialTranslation case final previous?
          when mounted && _verifiedChapterReady) {
        await _openChapterTranslation(
          whole: previous.whole,
          previous: previous,
        );
      }
      if (mounted && _style.autoEnabled && _ready && _images.isEmpty) {
        _resumeAutomation = true;
        _restoreAutomation();
      }
    }
  }

  void _update(VoidCallback change) => setState(change);

  void _moved(ReaderProgress progress) {
    if (!_ready) return;
    // A long chapter can finish layout while a toolbar popup is open.
    // Resolving a fraction to its first text offset must keep its owner mounted.
    final previous = _progress.value.offset;
    final initialLayout = progress.pages > 0 && previous == null;
    if (_controls && !initialLayout && progress.offset != previous) {
      setState(() => _controls = false);
    }
    // Layout can report page zero for a short resumed chapter. Only actual
    // navigation should replace a more precise saved location.
    if (_restoringPosition &&
        _progress.value.pages > 0 &&
        previous != progress.offset) {
      _restoringPosition = false;
    }
    _progress.value = progress;
    _saveTimer ??= Timer(const Duration(seconds: 3), () {
      _saveTimer = null;
      _savePosition();
    });
  }

  void _savePosition() {
    if (!_ready || (widget.workReading != null && !_marksAllowed())) return;
    if (_restoringPosition) return;
    final progress = _progress.value;
    final location = _shelfLocation(_chapter, progress);
    if (location == null) return;
    if (_lastSavedChapter == _chapter.id &&
        _lastSavedProgress?.offset == progress.offset &&
        _lastSavedProgress?.fraction == progress.fraction) {
      return;
    }
    _lastSavedChapter = _chapter.id;
    _lastSavedProgress = progress;
    unawaited(
      _books.store
          .saveReadingPosition(
            widget.book,
            location.chapter,
            location.fraction,
            location.offset,
            editionScope: widget.workReading?.scope,
            allowed: _editionPositionAccess(),
          )
          .onError((_, _) {
            _lastSavedChapter = null;
          }),
    );
  }

  Future<void> _open(
    BookChapter chapter, {
    bool resume = false,
    ReaderProgress? location,
    bool lastImage = false,
    bool savedTextOnly = false,
  }) async {
    final token = _beginChapter(chapter, location, lastImage: lastImage);
    _positions = null;
    _restoringPosition = false;
    try {
      if (widget.workReading case final work?) {
        await _loadWorkChapter(work, chapter, token, location);
        return;
      }
      if (savedTextOnly) {
        await _loadSavedTextChapter(chapter, token, location);
        return;
      }
      if (!widget.offlineOnly) await _preloader.enter(chapter, token);
      final saved = resume && location == null
          ? await _books.store.entry(widget.book)
          : null;
      token.check();
      final restored =
          location ??
          (saved?.last == chapter.id
              ? readerProgress(
                  saved!.position.clamp(0.0, 1.0),
                  offset: saved.textOffset,
                )
              : readerProgress(0));
      _progress.value = restored;
      _restoringPosition =
          resume &&
          (saved?.last == chapter.id || location != null) &&
          widget.book.kind == BookKind.text;
      if (widget.book.kind == BookKind.comic) {
        if (!await _loadImageChapter(chapter, token)) {
          _fail(token, '章节没有可阅读的图片');
        }
        return;
      }
      await _loadTextChapter(chapter, token);
    } on ChapterContentBlocked catch (error) {
      if (mounted && identical(_token, token) && !token.isCancelled) {
        _blockedChapter = error;
        _fail(token, error.message);
      }
    } on ContentBlocked catch (error) {
      _fail(token, error.message);
    } on FormatException catch (error) {
      if (error is BookChapterPageException ||
          widget.offlineOnly ||
          isRebuiltBookChapter(chapter) ||
          savedTextOnly ||
          widget.workReading != null ||
          widget.book.kind == BookKind.comic) {
        _fail(token, error.message);
        return;
      }
      try {
        if (!await _loadImageChapter(chapter, token)) {
          _fail(token, error.message);
        }
      } on Exception {
        _fail(token, error.message);
      }
    } on SourceCertificateFailure catch (error) {
      if (mounted && identical(_token, token) && !token.isCancelled) {
        _certificateError = error;
        _temporaryCertificate = null;
        _fail(token, error.message);
      }
    } on RemoteFailure catch (error) {
      if (!widget.offlineOnly &&
          !isRebuiltBookChapter(chapter) &&
          !savedTextOnly &&
          widget.workReading == null &&
          widget.book.kind != BookKind.comic &&
          error.kind == FailureKind.invalid &&
          error.message.contains('大小限制')) {
        try {
          if (!await _loadImageChapter(chapter, token)) {
            _fail(token, error.message);
          }
        } on Exception {
          _fail(token, error.message);
        }
      } else {
        _fail(token, error.message);
      }
    } on Exception {
      _fail(token, '无法打开正文或内容受限');
    }
  }

  Future<void> _loadTextChapter(
    BookChapter chapter,
    CancellationToken token,
  ) async {
    var mixed = <BookChapterSegment>[];
    final result = await _books.withTemporarySourceCertificate(
      widget.book.sourceId,
      _temporaryCertificate,
      () => withBookPagePrompt(
        context,
        _books,
        widget.book.sourceId,
        () => _books.readWithFallback(
          widget.book,
          chapter,
          token,
          automatic: _style.automatic,
          onSegments: (parts) => mixed = parts,
          onPositions: (map) {
            if (!token.isCancelled) _positions = map;
          },
          offlineOnly: widget.offlineOnly,
        ),
      ),
    );
    if (!mounted || token.isCancelled) return;
    final images = result.text.trimLeft().startsWith('[')
        ? await _books.imageAddressesInText(
            result.sourceBook,
            result.sourceChapter,
            result.text,
            token,
          )
        : const <Uri>[];
    if (mixed.isEmpty &&
        (images.isEmpty || widget.book.kind == BookKind.text)) {
      try {
        mixed = await _books.mixedReading(
          result.sourceBook,
          result.sourceChapter,
          token,
          offlineOnly: widget.offlineOnly,
          expectedText: result.text,
        );
      } on Exception {
        token.check();
        // Reviewed text remains readable when optional media is unavailable.
      }
    }
    if (!mounted || token.isCancelled) return;
    final body = _cleanText(
      result.sourceBook,
      result.sourceChapter,
      result.text,
    );
    mixed = [
      for (final part in mixed)
        if (part is BookTextSegment)
          BookTextSegment(
            _cleanText(result.sourceBook, result.sourceChapter, part.text),
          )
        else
          part,
    ];
    setState(() {
      final resolved = result.sourceChapter;
      if (result.sourceBook.id == widget.book.id &&
          resolved.id == chapter.id &&
          _chapter.id == chapter.id &&
          resolved.title != chapter.title) {
        final index = _index;
        if (index >= 0) {
          _chapters = List.of(_chapters)..[index] = resolved;
          _chapter = chapter = resolved;
        }
      }
      if (mixed.isNotEmpty) {
        _mixedSegments = layoutBookIllustrations(mixed);
        _images = mixed
            .whereType<BookImageSegment>()
            .map((part) => part.address)
            .toList();
        _imageBook = result.sourceBook;
        _imageSourceChapter = result.sourceChapter;
      } else if (images.isEmpty) {
        _text = _chapterPresentation(chapter.title, body).text;
        _setTextMarkVersion(chapter);
        unawaited(_reloadTextMarks());
      } else {
        _images = images;
        _imageBook = result.sourceBook;
        _imageSourceChapter = result.sourceChapter;
      }
      _sourceStatus = widget.offlineOnly
          ? '仅离线'
          : result.sourceBook.id == widget.book.id
          ? ''
          : '已换源 · ${result.sourceBook.uri.host}';
      _loading = false;
    });
    if (_images.isNotEmpty) _restoringPosition = false;
    _applyLastImagePosition();
    _schedulePreload();
    _restoreAutomation();
    _rememberChapterCatalog(chapter, _progress.value);
  }

  BookLocation? _shelfLocation(BookChapter chapter, ReaderProgress progress) {
    if (widget.workReading == null && isRebuiltBookChapter(chapter)) {
      return _positions?.original(progress.fraction, progress.offset);
    }
    return (
      chapter: chapter,
      fraction: progress.fraction,
      offset: progress.offset,
    );
  }

  void _rememberChapterCatalog(BookChapter chapter, ReaderProgress progress) {
    final location = _shelfLocation(chapter, progress);
    if (location == null) {
      _readerNotice('原文与显示正文无法准确对应，已保留上次进度。');
      return;
    }
    if (_restoringPosition && isRebuiltBookChapter(chapter)) return;
    final catalog = _chapters;
    final persistCatalog =
        widget.book.sourceId != 'local' &&
        !isRebuiltBookChapter(chapter) &&
        !identical(_storedCatalog, catalog);
    if (persistCatalog) _storedCatalog = catalog;
    unawaited(
      _books.store
          .saveBook(
            widget.book,
            chapters: persistCatalog ? catalog : null,
            preserveCatalog: true,
            last: location.chapter,
            position: location.fraction,
            textOffset: location.offset,
          )
          .onError((_, _) {
            if (persistCatalog && identical(_storedCatalog, catalog)) {
              _storedCatalog = null;
            }
          }),
    );
  }

  Future<bool> _loadImageChapter(
    BookChapter chapter,
    CancellationToken token,
  ) async {
    final imageResponses = <Uri, Document>{};
    final images = await _books.withTemporarySourceCertificate(
      widget.book.sourceId,
      _temporaryCertificate,
      () => _books.chapterImages(
        widget.book,
        chapter,
        token,
        offlineOnly: widget.offlineOnly,
        onImageResponse: (uri, document) => imageResponses[uri] = document,
      ),
    );
    if (!mounted || token.isCancelled) return true;
    if (images.isEmpty) return false;
    setState(() {
      _images = images;
      _imageResponses = imageResponses;
      _imageBook = widget.book;
      _imageSourceChapter = chapter;
      _loading = false;
    });
    _applyLastImagePosition();
    _rememberChapterCatalog(chapter, _progress.value);
    return true;
  }

  void _applyLastImagePosition() {
    if (!_retryLastImage ||
        _images.isEmpty ||
        _style.mode == ReaderTurnMode.scroll) {
      return;
    }
    final count = _mixedSegments?.length ?? _images.length;
    final last =
        _mixedSegments?.lastIndexWhere((part) => part is BookImageSegment) ??
        count - 1;
    _progress.value = readerProgress(last / count, offset: last);
  }

  void _fail(CancellationToken token, String message) {
    if (mounted && !token.isCancelled) {
      _stopAutomation();
      setState(() {
        _loading = false;
        _error = message;
      });
    }
  }

  bool get _canCheckEnd =>
      !widget.offlineOnly &&
      _ready &&
      widget.workReading == null &&
      !_checkingEnd &&
      !isRebuiltBookChapter(_chapter) &&
      _index == _chapters.length - 1 &&
      widget.book.sourceId != 'local';

  bool _canCross(int direction) {
    final index = _index + direction;
    return _ready &&
        index >= 0 &&
        index < _chapters.length &&
        _chapters[index].titlesAllowed(_books.policy.textAllowed);
  }

  void _cross(int direction, {bool lastPage = true}) {
    if (_canCross(direction)) {
      if (_enterNeighbor(
        direction,
        readerProgress(direction < 0 && lastPage ? 1 : 0),
      )) {
        return;
      }
      if (_selection.isNotEmpty) _readerNotice('已离开选区所在章节');
      unawaited(
        _open(
          _chapters[_index + direction],
          location: readerProgress(direction < 0 && lastPage ? 1 : 0),
          lastImage: direction < 0 && lastPage,
        ),
      );
    } else if (direction > 0 && _selection.isEmpty && _canCheckEnd) {
      unawaited(_checkEnd());
    }
  }

  Future<void> _checkEnd() async {
    _checkingEnd = true;
    try {
      final check = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('已读到当前最后一章'),
          content: const Text('检测当前渠道更新及其他渠道的最新章节？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('稍后'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('检测更新'),
            ),
          ],
        ),
      );
      if (check != true || !mounted) return;
      final token = _endToken = CancellationToken();
      final current = _chapters.length;
      List<BookChapter>? fresh;
      List<BookEdition> editions = [];
      try {
        fresh = await _books.chapters(widget.book, token, refresh: true);
        if (fresh.length > current && mounted) {
          final currentChapter = fresh
              .where((item) => item.id == _chapter.id)
              .firstOrNull;
          if (currentChapter != null) {
            setState(() {
              _chapters = fresh!;
              _chapter = currentChapter;
            });
            await _books.store.saveBook(
              widget.book,
              chapters: fresh,
              preserveCatalog: true,
            );
          }
        }
      } on Exception {
        // Other channels may still be available.
      }
      try {
        if (_chapters.length <= current && !token.isCancelled) {
          editions = await _books.alternatives(
            widget.book,
            token,
            timeLimit: const Duration(seconds: 30),
          );
        }
      } on Exception {
        // The current channel's result is still useful.
      }
      if (!mounted || token.isCancelled || !_books.bookAllowed(widget.book)) {
        return;
      }
      final newer = editions.where((edition) {
        final match = _books.matchingChapter(edition.chapters, _chapter);
        return match != null &&
            edition.chapters.indexOf(match) < edition.chapters.length - 1;
      }).toList();
      final message = _chapters.length > current
          ? '当前渠道新增 ${_chapters.length - current} 章，可继续翻页。'
          : newer.isNotEmpty
          ? '其他渠道发现 ${newer.length} 个可能有更新的版本，请在详情页换源查看。'
          : fresh == null && editions.isEmpty
          ? '检测失败，请稍后重试。'
          : '暂未发现新章节。';
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } finally {
      _endToken = null;
      _checkingEnd = false;
    }
  }

  void _endSelectionForTurn() {
    if (_selecting) {
      _setSelecting(false);
    } else if (_selection.isNotEmpty) {
      _viewport.currentState?.clearSelection();
      _imageViewport.currentState?.clearSelection();
    }
  }

  void _page(int direction, {bool immediate = false}) {
    _stopAutomation();
    _endSelectionForTurn();
    if (_controls) {
      setState(() => _controls = false);
      if (_selection.isEmpty && !_selecting) _paperFocus.requestFocus();
    }
    if (_images.isNotEmpty) {
      _imageViewport.currentState?.turn(direction, immediate: immediate);
    } else if (_ready) {
      _viewport.currentState?.turn(direction, immediate: immediate);
    }
  }

  void _toggleControls() {
    _stopAutomation();
    if (_selection.isEmpty) ContextMenuController.removeAny();
    setState(() => _controls = !_controls);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _selection.isEmpty && !_selecting) {
        (_controls ? _contentsFocus : _paperFocus).requestFocus();
      }
    });
  }

  void _setSelecting(bool value) {
    if (!_ready || _selecting == value) return;
    _stopAutomation();
    if (!value) {
      _viewport.currentState?.clearSelection();
      _imageViewport.currentState?.clearSelection();
    }
    setState(() {
      _selecting = value;
      _controls = false;
    });
    _selectionLength.value = _selection.characters.length;
    _paperFocus.requestFocus();
  }

  void _selectionChanged(String value) {
    _selection = value;
    if (_selecting) _selectionLength.value = value.characters.length;
  }

  void _escapeReading() {
    if (_selecting) {
      _setSelecting(false);
    } else if (_selection.isNotEmpty) {
      _viewport.currentState?.clearSelection();
      _imageViewport.currentState?.clearSelection();
    } else if (_controls) {
      _toggleControls();
    }
  }

  void _readerNotice(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        margin: EdgeInsets.fromLTRB(16, 0, 16, _controls ? 110 : 54),
      ),
    );
  }

  KeyEventResult _readingKey(FocusNode node, KeyEvent event) {
    if (_controls || event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter) {
      if (event is KeyDownEvent) _toggleControls();
      return KeyEventResult.handled;
    }
    if (HardwareKeyboard.instance.isAltPressed ||
        HardwareKeyboard.instance.isControlPressed) {
      return KeyEventResult.ignored;
    }
    if (readerKeyDirection(key) case final direction?) {
      if (event is KeyDownEvent) _page(direction);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home || key == LogicalKeyboardKey.end) {
      final end = key == LogicalKeyboardKey.end;
      _stopAutomation();
      if (_selecting) _setSelecting(false);
      _viewport.currentState?.jump(end ? 1 : 0);
      _imageViewport.currentState?.jump(end);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _settings() => _editStyle(_fullSettings);

  Future<void> _fullSettings() => showReaderSettings(
    context,
    _style,
    _applyStyle,
    fontStore: _books.readerFonts,
    comic: _images.isNotEmpty,
    onCleanupRules: () => showReadingCleanupRules(context, _books, widget.book),
    onClearCache: () async {
      _preloader.cancel();
      setState(_neighbors.clear);
      try {
        await _books.store.clearReadingCache(widget.book);
        if (mounted) _readerNotice('本书临时阅读缓存已清除，离线下载保留');
      } on Exception {
        if (mounted) _readerNotice('清除缓存失败，请重试');
      }
    },
  );

  String _cleanText(Book book, BookChapter chapter, String original) =>
      cleanPreparedReadingText(_books, widget.book, book, chapter, original);

  void _schedulePreload() {
    if (_canJoin && _foreground) {
      for (final direction in [-1, 1]) {
        if (!_canCross(direction)) continue;
        final chapter = _chapters[_index + direction];
        if (!_neighbors.containsKey(chapter)) {
          unawaited(_prepareNeighbor(chapter, _token!));
        }
      }
    }
    if (widget.offlineOnly ||
        !_ready ||
        widget.workReading != null ||
        !_foreground ||
        _style.preloadChapters == 0 ||
        widget.book.sourceId == 'local' ||
        _images.isNotEmpty ||
        _index < 0) {
      _preloader.cancel();
      return;
    }
    final next = _chapters
        .skip(_index + 1)
        .take(_style.preloadChapters)
        .where((chapter) => !_neighbors.containsKey(chapter))
        .toList();
    if (_canJoin &&
        _style.mode == ReaderTurnMode.scroll &&
        _canCross(-1) &&
        !_neighbors.containsKey(_chapters[_index - 1])) {
      next.add(_chapters[_index - 1]);
    }
    _preloader.schedule(
      next,
      refillAt: _style.preloadRefillAt.clamp(0, _style.preloadChapters - 1),
      allowed: () async =>
          !_style.preloadUnmeteredOnly ||
          !(await (widget.platform?.isMetered() ??
              (defaultTargetPlatform == TargetPlatform.android
                  ? PlatformServices.queryMeteredConnection()
                  : Future.value(false)))),
    );
  }

  void _syncClock() {
    _clock?.cancel();
    _clock = null;
    if (!_foreground || !_style.status) return;
    _minute.value = DateTime.now();
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      _minute.value = DateTime.now();
    });
  }

  /// Shared by the full style sheet and the compact phone sheet.
  void _applyStyle(ReaderPreferences settings) {
    if (!mounted) return;
    final previous = _style;
    if (previous.immersive != settings.immersive) {
      _systemUi.apply(settings.immersive);
    }
    setState(() => _style = settings);
    if (previous.status != settings.status) _syncClock();
    if (previous.mode != settings.mode ||
        previous.preloadChapters != settings.preloadChapters ||
        previous.preloadRefillAt != settings.preloadRefillAt ||
        previous.preloadUnmeteredOnly != settings.preloadUnmeteredOnly) {
      _preloader.cancel();
      _schedulePreload();
    }
    if (!settings.autoEnabled) {
      _stopAutomation();
    } else if (!previous.autoEnabled ||
        previous.mode != settings.mode ||
        previous.autoSeconds != settings.autoSeconds) {
      if (!_configuring) _startAutomation();
    }
  }

  Future<void> _quickStyle() => _editStyle(() async {
    final more = await showReaderQuickStyle(
      context,
      _style,
      _applyStyle,
      paragraphs: _images.isEmpty,
    );
    if (mounted && more == true) {
      await _fullSettings();
    }
  });

  /// Opens a style sheet and persists the result once it closes; both sheets
  /// write the same preference record.
  Future<void> _editStyle(Future<void> Function() open) async {
    final wasRunning = _autoRunning;
    final wasEnabled = _style.autoEnabled;
    _configuring = true;
    _stopAutomation();
    try {
      await open();
    } finally {
      _configuring = false;
    }
    if (!mounted) return;
    if (_style.autoEnabled && _foreground && (wasRunning || !wasEnabled)) {
      _startAutomation();
    }
    try {
      await _books.store.write(readerPreferencesKey, _style.toJson());
    } on Exception {
      if (mounted) _readerNotice('阅读设置保存失败，请重试');
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_speechOwner != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _speechAccessChanged();
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_speech != null) {
      _speech!.removeListener(_speechChangeListener);
      _books.store.vault.removeListener(_speechAccessListener);
    }
    _automation.dispose();
    _systemUi.restore();
    _saveTimer?.cancel();
    _clock?.cancel();
    _minute.dispose();
    _preloader.dispose();
    _releaseReading();
    _books.readingCleanup.removeListener(_policyChanged);
    _books.store.vault.removeListener(_policyChanged);
    _savePosition();
    _speechChapterHandoff?.cancel();
    _token?.cancel();
    _endToken?.cancel();
    _books.policy.removeListener(_policyChanged);
    _books.sourceRiskChanges.removeListener(_policyChanged);
    unawaited(_speech?.stopOwned(_speechOwner));
    _paperFocus.dispose();
    _contentsFocus.dispose();
    _selectionLength.dispose();
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = _style.paper.palette(Theme.of(context).colorScheme);
    final readerTheme = ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: palette.accent,
        brightness: palette.brightness,
        surface: palette.paper,
      ),
    );
    return Theme(
      data: readerTheme,
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(
            LogicalKeyboardKey.pageDown,
            includeRepeats: false,
          ): () =>
              _page(1),
          const SingleActivator(
            LogicalKeyboardKey.pageUp,
            includeRepeats: false,
          ): () =>
              _page(-1),
          const SingleActivator(
            LogicalKeyboardKey.arrowLeft,
            alt: true,
            includeRepeats: false,
          ): () =>
              _skipChapter(-1),
          const SingleActivator(
            LogicalKeyboardKey.arrowRight,
            alt: true,
            includeRepeats: false,
          ): () =>
              _skipChapter(1),
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              _showFind,
          const SingleActivator(LogicalKeyboardKey.escape): _escapeReading,
          const SingleActivator(
            LogicalKeyboardKey.keyA,
            control: true,
            shift: true,
            includeRepeats: false,
          ): () =>
              _setSelecting(!_selecting),
        },
        child: ReaderWakeScope(
          active: _ready,
          child: Scaffold(
            backgroundColor: palette.paper,
            body: PopScope(
              canPop: !_selecting,
              onPopInvokedWithResult: (popped, _) {
                if (!popped && _selecting) _setSelecting(false);
              },
              child: BookBackGesture(
                onBack: () => unawaited(Navigator.maybePop(context)),
                child: _readerBody(palette),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _readerBody(ReaderPalette palette) => Stack(
    fit: StackFit.expand,
    children: [
      Positioned.fill(
        child: ReaderPaperSurface(palette: palette, texture: _style.texture),
      ),
      ReaderSafeArea(
        preferences: _style,
        child: Listener(
          onPointerDown: (event) {
            _stopAutomation();
          },
          onPointerSignal: (_) => _stopAutomation(),
          child: RepaintBoundary(child: _content(palette)),
        ),
      ),
      if (_controls || !_ready)
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          child: SafeArea(bottom: false, child: _topBar(palette)),
        ),
      if (_selecting && !_controls && _ready)
        Positioned(
          right: 12,
          top: 0,
          child: SafeArea(
            child: FilledButton.tonal(
              onPressed: () => _setSelecting(false),
              child: const Text('完成选择'),
            ),
          ),
        ),
      if (_ready)
        Positioned(
          bottom: 0,
          left: 0,
          right: 0,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ..._readerSpeechBars(palette),
                if (_selecting)
                  IgnorePointer(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _selectionLength,
                      builder: (_, count, _) => Text(
                        count > 0
                            ? '已选 $count 字'
                            : readerUsesMouseSelection(context)
                            ? '拖动鼠标选择文字'
                            : '长按选词，拖动手柄调整',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.ink,
                          backgroundColor: palette.paper,
                        ),
                      ),
                    ),
                  )
                else
                  _controls ? _menu(palette) : _footer(palette),
              ],
            ),
          ),
        ),
    ],
  );

  void _skipChapter(int direction) {
    _stopAutomation();
    _cross(direction, lastPage: false);
  }

  Widget _readingError(ReaderPalette palette) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: TextStyle(color: palette.ink),
            ),
            TextButton(
              onPressed: () => _open(
                _chapter,
                resume: true,
                location: _retryPosition,
                lastImage: _retryLastImage,
              ),
              child: const Text('重试正文'),
            ),
            if (_certificateError case final failure?
                when _books.canConfirmCertificate(
                  widget.book.sourceId,
                  failure,
                ))
              TextButton(
                onPressed: () async {
                  if (await confirmBookCertificate(context, failure) &&
                      mounted &&
                      identical(_certificateError, failure) &&
                      _books.canConfirmCertificate(
                        widget.book.sourceId,
                        failure,
                      )) {
                    _temporaryCertificate = failure;
                    await _open(
                      _chapter,
                      resume: true,
                      location: _retryPosition,
                      lastImage: _retryLastImage,
                    );
                  }
                },
                child: const Text('临时加载'),
              ),
            if ((widget.offlineOnly || widget.workReading != null) &&
                _marksAllowed())
              TextButton(onPressed: _showChapters, child: const Text('打开章节目录')),
            if (_blockedChapter case final block?) ...[
              TextButton(
                onPressed: () async {
                  if (await reviewBlockedChapter(context, _books, block) &&
                      mounted) {
                    await _open(
                      _chapter,
                      resume: true,
                      location: _retryPosition,
                      lastImage: _retryLastImage,
                    );
                  }
                },
                child: const Text('验证并查看命中原因 / 复核'),
              ),
              TextButton(
                onPressed: () => editDetectedReplacement(context, _books),
                child: const Text('设置替换并继续阅读'),
              ),
              if (_index < _chapters.length - 1)
                TextButton(
                  onPressed: () => _open(_chapters[_index + 1]),
                  child: const Text('跳过本章，阅读下一章'),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _content(ReaderPalette palette) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return _readingError(palette);
    }
    return Focus(
      focusNode: _paperFocus,
      autofocus: !_controls,
      onKeyEvent: _readingKey,
      child: _images.isNotEmpty
          ? _imageContent(palette)
          : _textContent(palette),
    );
  }

  Widget _imageContent(ReaderPalette palette) => BookImageChapter(
    key: _imageViewport,
    loadImage: (address, token) => _books.chapterImageBytes(
      _imageBook ?? widget.book,
      address,
      token,
      chapter: _imageSourceChapter,
      offlineOnly: widget.offlineOnly,
      imageResponse: _imageResponses[address],
    ),
    images: _images,
    segments: _mixedSegments,
    mode: _style.mode.comicMode,
    animate: _style.animate,
    textStyle: _style.bodyStyle.copyWith(color: palette.ink),
    textAlign: _style.justify ? TextAlign.justify : TextAlign.start,
    margin: _style.margin,
    selecting: _selecting,
    onSelectionChanged: _selectionChanged,
    onMenu: _toggleControls,
    onTurn: _page,
    onEndSelection: _endSelectionForTurn,
    onWheelTurn: (direction) => _page(direction, immediate: true),
    initialFraction: _progress.value.fraction,
    initialPart: _progress.value.offset,
    onPartChanged: (part) {
      if (part == _progress.value.offset) return;
      _moved(readerProgress(part / _comicPartCount, offset: part));
    },
    onPrevious: _canCross(-1) ? () => _cross(-1) : null,
    onNext: _canCross(1) || _canCheckEnd ? () => _cross(1) : null,
    nextLabel: _canCheckEnd ? '检测更新' : '下一章',
    onContents: _showChapters,
  );

  Widget _textContent(ReaderPalette palette) => ReaderTapZones(
    horizontal: _style.mode.horizontal,
    selecting: _selecting,
    mouseBodyInset: (width) => readerBodyInset(width, _style.margin),
    mouseTopGutter: 8,
    mouseBottomGutter: 30,
    turnOnWheel: (direction) =>
        _viewport.currentState?.turnOnWheel(direction) == true,
    prioritizeWheel: _style.mode != ReaderTurnMode.scroll,
    selectionActive: () => _selection.isNotEmpty,
    onEndSelection: _endSelectionForTurn,
    onTurn: _page,
    onWheelTurn: (direction) => _page(direction, immediate: true),
    onMenu: _toggleControls,
    child: ReaderViewport(
      key: _viewport,
      previous: _neighbor(-1),
      next: _neighbor(1),
      onJoin: _canJoin
          ? (direction, progress) =>
                _enterNeighbor(direction, progress, continuous: true)
          : null,
      text: _text,
      titleLength: _chapter.title.length,
      style: _style.bodyStyle.copyWith(color: palette.ink),
      palette: palette,
      mode: _style.mode,
      selecting: _selecting,
      animate: _style.animate,
      texture: _style.texture,
      margin: _style.margin,
      paragraphSpacing: _style.paragraphSpacing,
      align: _style.justify ? TextAlign.justify : TextAlign.start,
      initial: _progress.value,
      highlight: _speech?.highlight == true
          ? _lastSpoken ?? _highlight
          : _highlight,
      onProgress: _moved,
      canCross: _canCross,
      onBoundary: _cross,
      onSelection: _selectionChanged,
      onReadSelection: _readSelectionAction,
      onCreativeSelection: _originalCreativeAvailable
          ? _openOriginalCreative
          : null,
      onStorySelection:
          _workContinuityReady && widget.workReading?.canEditStory == true
          ? _openChapterContinuity
          : null,
      readingSelectionLabel: _readSelectionLabel,
      onSpeakSelection: _canSpeak
          ? (range) => _startSpeech(range.start, range.end)
          : null,
      onAnnotate: _addAnnotation,
      onMark: _editTextMark,
      marks: _marksOnCurrentText,
      onCleanup: _cleanupSelection,
    ),
  );
}

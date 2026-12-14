part of 'rich_reader_page.dart';

typedef _PublicationQuestionAccess = ({
  RichDocumentQuestionSource original,
  File file,
  String displayPolicy,
  void Function() check,
  Future<void> Function() verifyFile,
});

extension _RichReaderQuestion on _RichReaderState {
  bool get _publicationQuestionEntry =>
      _ready &&
      _bookAllowed &&
      widget.document?.isAllowed() == true &&
      widget.document?.readOnly == false &&
      widget.document?.questionSource?.digest == widget.book.uri.path &&
      widget.pdfEdition == null &&
      !widget.repository.store.vault.isPrivate(widget.book.id);

  Future<void> _openPublicationQuestionMenu() =>
      _isPdf ? _preparePdfPublicationQuestion() : _preparePublicationQuestion();

  Future<void> _preparePublicationQuestion([ReadingRange? selected]) async {
    final source = _epubSource;
    if (!_publicationQuestionEntry || source == null) return;
    final format = widget.preparedSections == null ? 'EPUB' : 'Kindle';
    final chapter = _chapters[_index];
    final index = _index;
    void requireCurrent() {
      if (!identical(_epubSource, source) || index != _index) {
        throw const RequestCancelled();
      }
    }

    try {
      _stop();
      final range = _publicationQuestionRange(source.text, selected, format);
      await _startPublicationQuestion(
        chapter: chapter,
        location: '第 ${index + 1} 章 · ${chapter.title}',
        selectionLabel: selected == null ? '本次 $format 原文范围' : '本次 $format 选区',
        text: source.text,
        range: range,
        requireCurrent: requireCurrent,
        showCitation: _showReflowQuestionCitation,
      );
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && _ready) _readerNotice(error.message);
    } on Exception {
      if (mounted && _ready) _readerNotice('此章暂不能用于问答');
    }
  }

  Future<void> _startPublicationQuestion({
    required BookChapter chapter,
    required String location,
    required String selectionLabel,
    required String text,
    required ReadingRange range,
    required void Function() requireCurrent,
    required FutureOr<bool> Function(VersionAnchor) showCitation,
  }) async {
    final repository = widget.repository;
    final models = repository.modelBindings;
    final policy = repository.modelSharingPolicy?.call();
    final access = _capturePublicationQuestion(requireCurrent);
    if (models == null || policy == null || access == null) return;
    void check(String text) => _checkPublicationQuestionText(access, text);

    final display = _publicationQuestionVersion(access, chapter, text);
    final anchor = display.anchor(chapter.id, range.start, range.end);
    check(anchor.quote);
    final authorization = BookModelAuthorization(
      defaults: models,
      policy: policy,
      store: repository.store,
      book: widget.book,
      selection: anchor,
      checkScope: access.check,
      validateSource: () async {
        await access.verifyFile();
        return anchor;
      },
    );
    await _showPublicationQuestion(
      authorization,
      location,
      selectionLabel,
      check,
      showCitation,
    );
  }

  _PublicationQuestionAccess? _capturePublicationQuestion(
    void Function() requireCurrent,
  ) {
    final original = widget.document?.questionSource;
    if (!_publicationQuestionEntry || original == null) return null;
    final file = widget.file;
    final book = widget.book;
    final displayPolicy = _policySnapshot;
    void check() {
      if (!mounted ||
          !_publicationQuestionEntry ||
          widget.file != file ||
          widget.book.id != book.id ||
          widget.document?.questionSource != original ||
          displayPolicy != _policySnapshot) {
        throw const RequestCancelled();
      }
      requireCurrent();
    }

    return (
      original: original,
      file: file,
      displayPolicy: displayPolicy,
      check: check,
      verifyFile: () => _verifyPublicationQuestionFile(file, original, check),
    );
  }

  void _checkPublicationQuestionText(
    _PublicationQuestionAccess access,
    String text,
  ) {
    access.check();
    if (!widget.repository.policy.textAllowed(text)) {
      throw const FormatException('当前阅读权限限制此内容');
    }
  }

  VersionChapter _publicationQuestionVersion(
    _PublicationQuestionAccess access,
    BookChapter chapter,
    String text, {
    String? geometry,
  }) => VersionChapter(
    baseId: access.original.digest,
    chapterId: chapter.id,
    revision: access.original.digest,
    displayPolicyVersion: geometry == null
        ? access.displayPolicy
        : '${access.displayPolicy}:$geometry',
    paragraphs: [VersionParagraph(chapter.id, text)],
  );

  Listenable get _publicationQuestionChanges => Listenable.merge([
    widget.repository.policy,
    widget.repository.moduleChanges,
    widget.repository.store.vault,
    widget.documentChanges,
  ]);

  ReadingRange _publicationQuestionRange(
    String text,
    ReadingRange? selected,
    String format,
  ) {
    const limit = BookReadingAssistant.maxQuoteLength;
    if (selected != null && selected.end - selected.start > limit) {
      throw FormatException('请选择更短的 $format 正文范围');
    }
    if (text.replaceAll('\uFFFC', '').trim().isEmpty) {
      throw FormatException('此章没有可用于问答的 $format 文字');
    }
    var start =
        selected?.start ??
        (_sourceOffset ?? 0).clamp(
          0,
          (text.length - limit).clamp(0, text.length),
        );
    if (selected == null && !versionTextBoundary(text, start)) start--;
    var end = selected?.end ?? (start + limit).clamp(start, text.length);
    if (selected == null && !versionTextBoundary(text, end)) end--;
    if (start < 0 ||
        end <= start ||
        end > text.length ||
        text.substring(start, end).replaceAll('\uFFFC', '').trim().isEmpty) {
      throw FormatException('请选择 $format 中可见的正文文字');
    }
    return (start: start, end: end);
  }

  Future<void> _verifyPublicationQuestionFile(
    File file,
    RichDocumentQuestionSource expected,
    void Function() requireCurrent,
  ) async {
    requireCurrent();
    var size = 0;
    final contents = file.openRead(0, expected.bytes + 1).map((block) {
      requireCurrent();
      size += block.length;
      return block;
    });
    final checked = (await sha256.bind(contents).first).toString();
    requireCurrent();
    if (size != expected.bytes || checked != expected.digest) {
      throw const FormatException('出版原件的摘要已变化，请重新打开');
    }
  }

  Future<void> _showPublicationQuestion(
    BookModelAuthorization authorization,
    String chapter,
    String selectionLabel,
    void Function(String) check,
    FutureOr<bool> Function(VersionAnchor) showCitation, {
    BookQuestionThread? thread,
    (int, int)? revision,
  }) async {
    final assistant = widget.repository.configuredAssistant;
    if (assistant == null) return;
    bool allowed() {
      try {
        authorization.checkScope();
        return revision == null || authorization.policy.revision == revision;
      } on RequestCancelled {
        return false;
      }
    }

    if (!allowed()) return;
    final changes = _publicationQuestionChanges;
    final prepared = thread != null
        ? await authorization.inspect(ModelScene.question)
        : null;
    if (!mounted || !allowed()) return;
    final plan = prepared != null && assistant.supports(prepared)
        ? prepared
        : await showBookModelPreflight(
            context,
            authorization: authorization,
            chapter: chapter,
            selectionLength:
                authorization.questionScope?.textLength ??
                authorization.selection.quote.length,
            selectionLabel: selectionLabel,
            changes: changes,
            allowed: allowed,
            canPrepare: assistant.supports,
            initialScene: ModelScene.question,
            fixedScene: true,
          );
    if (plan == null || !mounted || !allowed()) return;
    final request = assistant.open(
      authorization,
      plan,
      check,
      questionHistory: const [],
    );
    final conversation = thread ?? BookQuestionThread();
    final citation = await showBookConfiguredQuestion(
      context,
      request,
      changes,
      chapter: chapter,
      thread: conversation,
      canDispatch: () => canDispatchBookModelWork(widget.platform, () {
        final state = WidgetsBinding.instance.lifecycleState;
        return state == null || state == AppLifecycleState.resumed;
      }),
    );
    if (citation == null || !mounted || !allowed()) return;
    await request.revalidate();
    if (!mounted || !allowed()) return;
    if (authorization.questionScope case final scope?) {
      scope.sourceForCitation(citation);
    } else {
      authorization.selection.rangeOf(citation);
    }
    if (!await showCitation(citation) || !mounted || !allowed()) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('已定位本条出处'),
        duration: const Duration(seconds: 10),
        action: SnackBarAction(
          label: '返回问答',
          onPressed: () async {
            try {
              await _showPublicationQuestion(
                authorization,
                chapter,
                selectionLabel,
                check,
                showCitation,
                thread: conversation,
                revision: plan.revision,
              );
            } on RequestCancelled {
              return;
            } on Exception {
              if (mounted && _ready) _readerNotice('原问答范围已不可用');
            }
          },
        ),
      ),
    );
  }

  bool _showReflowQuestionCitation(VersionAnchor citation) {
    _clearSelection();
    _searchInput.clear();
    _update(() {
      _clearEpubSearch();
      _query = '';
      _selecting = false;
      _publicationQuestionHighlight = (
        start: citation.start,
        end: citation.end,
      );
    });
    _hideControls();
    _seekEpub(0, offset: citation.start);
    _readingFocus.requestFocus();
    return true;
  }
}

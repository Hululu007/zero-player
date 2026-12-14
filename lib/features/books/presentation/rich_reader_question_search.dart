part of 'rich_reader_page.dart';

extension _RichReaderQuestionSearch on _RichReaderState {
  Future<void> _searchPublicationQuestions() async {
    final chapters = _chapters;
    final sections = _sections;
    final viewer = _isPdf && _pdf.isReady ? _pdf.document : null;
    if (chapters.isEmpty || (_isPdf ? viewer == null : sections == null)) {
      return;
    }
    if (viewer != null && !pdfAllowsTextCopy(viewer.permissions)) {
      _readerNotice('此 PDF 禁止复制文字，无法用于问答');
      return;
    }
    final access = _capturePublicationQuestion(() {
      if (!identical(chapters, _chapters) ||
          !identical(sections, _sections) ||
          viewer != null &&
              (!_pdf.isReady || !identical(_pdf.document, viewer))) {
        throw const RequestCancelled();
      }
    });
    if (access == null) return;
    _stop();
    ScaffoldMessenger.maybeOf(context)?.removeCurrentSnackBar();
    bool allowed() {
      try {
        access.check();
        return true;
      } on RequestCancelled {
        return false;
      }
    }

    try {
      final scope = await chooseBookQuestionSearch(
        context,
        chapterCount: chapters.length,
        unit: viewer == null ? BookQuestionUnit.chapter : BookQuestionUnit.page,
        allowed: allowed,
        changes: _publicationQuestionChanges,
        scan: (search, through, token, progress) {
          void check() {
            token.check();
            access.check();
            final state = WidgetsBinding.instance.lifecycleState;
            if (state != null && state != AppLifecycleState.resumed) {
              throw const RequestCancelled();
            }
          }

          return viewer == null
              ? _scanReflowQuestion(
                  access,
                  search,
                  through,
                  token,
                  progress,
                  check,
                )
              : _scanPdfQuestion(
                  access,
                  search,
                  through,
                  token,
                  progress,
                  check,
                );
        },
      );
      if (scope == null || !allowed()) return;
      await _askPublicationSearch(access, scope, viewer);
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && _ready) _readerNotice(error.message);
    } on Exception {
      if (mounted && _ready) _readerNotice('此范围暂不能用于问答');
    }
  }

  Future<BookQuestionSearchResult> _scanReflowQuestion(
    _PublicationQuestionAccess access,
    BookQuestionSearch search,
    int through,
    CancellationToken token,
    void Function(int, int) progress,
    void Function() check,
  ) async {
    await _verifyPublicationQuestionFile(access.file, access.original, check);
    final result = await search.scanBatches(
      List.generate(through, (index) => index + 1),
      (chapters, visit) async {
        for (final number in chapters) {
          check();
          final chapter = _chapters[number - 1];
          final text = _reflowQuestionText(number);
          visit(
            number,
            _publicationSearchable(chapter, text)
                ? (
                    title: chapter.title,
                    body: text,
                    visibleFrom: 0,
                    anchor: (start, end) => _publicationQuestionVersion(
                      access,
                      chapter,
                      text,
                    ).anchor(chapter.id, start, end),
                  )
                : null,
          );
        }
      },
      token,
      progress,
      batchSize: 4,
    );
    await _verifyPublicationQuestionFile(access.file, access.original, check);
    return result;
  }

  Future<BookQuestionSearchResult> _scanPdfQuestion(
    _PublicationQuestionAccess access,
    BookQuestionSearch search,
    int through,
    CancellationToken token,
    void Function(int, int) progress,
    void Function() check,
  ) => _withVerifiedPdfQuestionFile(access.file, access.original, check, (
    document,
  ) async {
    if (document.pages.length != _chapters.length) {
      throw const FormatException('PDF 页序已变化，请重新打开');
    }
    final result = await search.scan(
      List.generate(through, (index) => index + 1),
      (number) async {
        check();
        final chapter = _chapters[number - 1];
        final page = await document.pages[number - 1].loadStructuredText();
        check();
        if (!_pdfPageIsSearchable(page) ||
            !_publicationSearchable(chapter, page.fullText)) {
          return null;
        }
        return (
          title: chapter.title,
          body: page.fullText,
          visibleFrom: 0,
          anchor: (start, end) =>
              _pdfSearchAnchor(access, chapter, page, start, end),
        );
      },
      token,
      progress,
    );
    await _verifyPublicationQuestionFile(access.file, access.original, check);
    return result;
  });

  bool _publicationSearchable(BookChapter chapter, String text) =>
      text.replaceAll('\uFFFC', '').trim().isNotEmpty &&
      widget.repository.policy.textAllowed(chapter.title) &&
      widget.repository.policy.textAllowed(text);

  String _reflowQuestionText(int number) => number - 1 == _index
      ? _epubSource!.text
      : EpubSource.canonicalText(_sections![number - 1].html);

  BookChapter _searchQuestionChapter(BookQuestionSource source) {
    final chapter = _chapters.elementAtOrNull(source.number - 1);
    if (chapter == null ||
        chapter.id != source.anchor.chapterId ||
        chapter.title != source.title) {
      throw const FormatException('出版原件的章页顺序已变化，请重新打开');
    }
    return chapter;
  }

  Future<void> _askPublicationSearch(
    _PublicationQuestionAccess access,
    BookQuestionScope scope,
    PdfDocument? viewer,
  ) async {
    final repository = widget.repository;
    final models = repository.modelBindings;
    final policy = repository.modelSharingPolicy?.call();
    if (models == null || policy == null) return;
    void check(String text) => _checkPublicationQuestionText(access, text);
    scope.checkText(check);

    final authorization = BookModelAuthorization.question(
      defaults: models,
      policy: policy,
      store: repository.store,
      book: widget.book,
      scope: scope,
      checkScope: access.check,
      validateCorpus: access.verifyFile,
      validateSource: (source) =>
          _verifyPublicationSearchSource(access, source, viewer),
    );
    await _showPublicationQuestion(
      authorization,
      '${widget.book.title} · ${scope.retrievalLabel}',
      '所选${scope.unit.label}的正文片段',
      check,
      (citation) =>
          _showPublicationSearchCitation(access, scope, citation, viewer),
    );
  }

  Future<VersionAnchor> _verifyPublicationSearchSource(
    _PublicationQuestionAccess access,
    BookQuestionSource source,
    PdfDocument? viewer,
  ) async {
    access.check();
    final chapter = _searchQuestionChapter(source);
    final VersionAnchor current;
    if (viewer == null) {
      final text = _reflowQuestionText(source.number);
      if (!_publicationSearchable(chapter, text)) {
        throw const FormatException('所选章节已无法用于问答');
      }
      current = _publicationQuestionVersion(
        access,
        chapter,
        text,
      ).anchor(chapter.id, source.anchor.start, source.anchor.end);
    } else {
      final page = await _viewedPdfQuestionPage(source.number, access.check);
      if (page == null ||
          !_pdfPageIsSearchable(page) ||
          !_publicationSearchable(chapter, page.fullText)) {
        throw const FormatException('所选 PDF 页面已无法用于问答');
      }
      current = _pdfSearchAnchor(
        access,
        chapter,
        page,
        source.anchor.start,
        source.anchor.end,
      );
    }
    access.check();
    return current;
  }

  Future<bool> _showPublicationSearchCitation(
    _PublicationQuestionAccess access,
    BookQuestionScope scope,
    VersionAnchor citation,
    PdfDocument? viewer,
  ) async {
    access.check();
    final source = scope.sourceForCitation(citation);
    final chapter = _searchQuestionChapter(source);
    if (viewer != null) {
      final page = await _viewedPdfQuestionPage(source.number, access.check);
      if (page == null) return false;
      source.anchor.rangeOf(
        _pdfSearchAnchor(
          access,
          chapter,
          page,
          source.anchor.start,
          source.anchor.end,
        ),
      );
      return _showPdfQuestionCitation(viewer, page, citation, access.check);
    }
    _openSection(source.number - 1, offset: citation.start);
    access.check();
    final shown = _epubSource?.text;
    if (shown == null) return false;
    citation.rangeOf(
      _publicationQuestionVersion(
        access,
        chapter,
        shown,
      ).anchor(chapter.id, citation.start, citation.end),
    );
    return _showReflowQuestionCitation(citation);
  }

  bool _pdfPageIsSearchable(PdfPageText page) =>
      page.fullText.length == page.charRects.length &&
      page.charRects.any((rect) => rect.isNotEmpty);

  VersionAnchor _pdfSearchAnchor(
    _PublicationQuestionAccess access,
    BookChapter chapter,
    PdfPageText page,
    int start,
    int end,
  ) {
    if (start < 0 || end <= start || end > page.charRects.length) {
      throw const FormatException('PDF 显示文字坐标已变化');
    }
    final bytes = ByteData((end - start) * 32);
    for (var index = start; index < end; index++) {
      final rect = page.charRects[index];
      final offset = (index - start) * 32;
      bytes
        ..setFloat64(offset, rect.left)
        ..setFloat64(offset + 8, rect.top)
        ..setFloat64(offset + 16, rect.right)
        ..setFloat64(offset + 24, rect.bottom);
    }
    final geometry = sha256.convert(bytes.buffer.asUint8List()).toString();
    return _publicationQuestionVersion(
      access,
      chapter,
      page.fullText,
      geometry: geometry,
    ).anchor(chapter.id, start, end);
  }
}

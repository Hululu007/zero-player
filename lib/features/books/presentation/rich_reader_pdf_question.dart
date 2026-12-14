part of 'rich_reader_page.dart';

extension _RichReaderPdfQuestion on _RichReaderState {
  PdfPageTextRange? _currentPdfQuestionSelection() {
    if (!_isPdf ||
        !_publicationQuestionEntry ||
        !_markAllowed() ||
        !_pdf.isReady) {
      return null;
    }
    final selection = _pdf.textSelectionDelegate;
    if (!selection.hasSelectedText || selection.isSelectingAllText) return null;
    final selected = selection.textSelectionPointRange;
    if (selected == null ||
        selected.start.text.pageNumber != selected.end.text.pageNumber ||
        !selected.start.isValid ||
        !selected.end.isValid) {
      return null;
    }
    final range = selected.start.text.getRangeFromAB(
      selected.start.index,
      selected.end.index,
    );
    return range.text.trim().isEmpty ? null : range;
  }

  ContextMenuButtonItem? _pdfQuestionItem(
    PdfViewerContextMenuBuilderParams params,
  ) {
    final selected = _currentPdfQuestionSelection();
    if (selected == null) return null;
    return ContextMenuButtonItem(
      label: '选区问答',
      onPressed: () {
        params.dismissContextMenu();
        _openPdfSelectionQuestion(selected);
      },
    );
  }

  void _openPdfSelectionQuestion(PdfPageTextRange selected) {
    final current = _currentPdfQuestionSelection();
    if (current == null ||
        current.pageNumber != selected.pageNumber ||
        current.start != selected.start ||
        current.end != selected.end ||
        current.text != selected.text) {
      if (mounted && _ready) _readerNotice('PDF 选区已变化，请重新选择');
      return;
    }
    unawaited(_preparePdfPublicationQuestion(current));
  }

  Future<void> _preparePdfPublicationQuestion([
    PdfPageTextRange? selected,
  ]) async {
    final expected = widget.document?.questionSource;
    if (!_publicationQuestionEntry || !_pdf.isReady || expected == null) return;
    final shown = _pdf.document;
    if (!pdfAllowsTextCopy(shown.permissions)) {
      _readerNotice('此 PDF 禁止复制文字，无法用于问答');
      return;
    }
    final number = selected?.pageNumber ?? _pdf.pageNumber ?? _index + 1;
    if (number < 1 || number > _chapters.length) return;
    final file = widget.file;
    void requireCurrent() {
      if (!mounted ||
          !_publicationQuestionEntry ||
          !_markAllowed() ||
          !_pdf.isReady ||
          !identical(_pdf.document, shown) ||
          widget.file != file ||
          widget.document?.questionSource != expected) {
        throw const RequestCancelled();
      }
    }

    try {
      _stop();
      final page = await _viewedPdfQuestionPage(number, requireCurrent);
      requireCurrent();
      if (page == null || page.fullText.trim().isEmpty) {
        throw const FormatException('此页没有可用于问答的文字');
      }
      final range = _pdfQuestionRange(page, selected);
      await _verifyPdfQuestionPage(file, page, expected, requireCurrent);
      await _startPublicationQuestion(
        chapter: _chapters[number - 1],
        location: '第 $number 页',
        selectionLabel: selected != null
            ? '本次 PDF 选区'
            : range.end == page.fullText.length
            ? '本次 PDF 页内原文'
            : '本次 PDF 页首片段',
        text: page.fullText,
        range: range,
        requireCurrent: requireCurrent,
        showCitation: (citation) =>
            _showPdfQuestionCitation(shown, page, citation, requireCurrent),
      );
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (mounted && _ready) _readerNotice(error.message);
    } on Exception {
      if (mounted && _ready) _readerNotice('此页暂不能用于问答');
    }
  }

  Future<PdfPageText?> _viewedPdfQuestionPage(
    int number,
    void Function() check,
  ) async => _pdf.useDocument((document) async {
    check();
    if (!pdfAllowsTextCopy(document.permissions)) {
      throw const FormatException('此 PDF 禁止复制文字，无法用于问答');
    }
    if (number < 1 || number > document.pages.length) {
      throw const FormatException('PDF 页序已变化，请重新打开');
    }
    final loaded = await document.pages[number - 1].waitForLoaded(
      timeout: const Duration(seconds: 10),
    );
    check();
    if (loaded == null) {
      throw const FormatException('PDF 页面仍在载入，请稍等后重试');
    }
    final text = await loaded.loadStructuredText();
    check();
    return text;
  }, ensureLoaded: false);

  ReadingRange _pdfQuestionRange(PdfPageText page, PdfPageTextRange? selected) {
    const limit = BookReadingAssistant.maxQuoteLength;
    final text = page.fullText;
    final start = selected?.start ?? 0;
    var end = selected?.end ?? text.length.clamp(0, limit);
    if (end - start > limit) {
      throw const FormatException('请选择更短的 PDF 正文范围');
    }
    if (selected == null && !versionTextBoundary(text, end)) end--;
    if (end <= start ||
        !versionTextBoundary(text, start) ||
        !versionTextBoundary(text, end) ||
        end > page.charRects.length) {
      throw const FormatException('无法定位此页的文字坐标');
    }
    if (selected != null && selected.pageText.fullText != text) {
      throw const FormatException('PDF 显示文字已变化，请重新选择');
    }
    if (text.substring(start, end).trim().isEmpty) {
      throw const FormatException('请选择 PDF 中可见的正文文字');
    }
    return (start: start, end: end);
  }

  Future<void> _verifyPdfQuestionPage(
    File file,
    PdfPageText shown,
    RichDocumentQuestionSource expected,
    void Function() requireCurrent,
  ) => _withVerifiedPdfQuestionFile(file, expected, requireCurrent, (
    original,
  ) async {
    if (shown.pageNumber > original.pages.length) {
      throw const FormatException('PDF 页序已变化，请重新打开');
    }
    final verified = await original.pages[shown.pageNumber - 1]
        .loadStructuredText();
    requireCurrent();
    if (verified.fullText != shown.fullText ||
        !listEquals(verified.charRects, shown.charRects)) {
      throw const FormatException('PDF 显示版本已变化，请重新打开');
    }
  });

  Future<T> _withVerifiedPdfQuestionFile<T>(
    File file,
    RichDocumentQuestionSource expected,
    void Function() requireCurrent,
    Future<T> Function(PdfDocument) read,
  ) async {
    final password = widget.document?.password;
    await _verifyPublicationQuestionFile(file, expected, requireCurrent);
    // The viewer opens a file reference. Bind its page text and character
    // coordinates to an independent reading of the registered original.
    var offered = false;
    final original = await PdfDocument.openFile(
      file.path,
      passwordProvider: password == null
          ? null
          : () {
              requireCurrent();
              if (offered) return null;
              offered = true;
              return password;
            },
    );
    try {
      requireCurrent();
      if (!pdfAllowsTextCopy(original.permissions)) {
        throw const FormatException('此 PDF 禁止复制文字，无法用于问答');
      }
      final result = await read(original);
      requireCurrent();
      return result;
    } finally {
      await original.dispose();
    }
  }

  Future<bool> _showPdfQuestionCitation(
    PdfDocument document,
    PdfPageText page,
    VersionAnchor citation,
    void Function() requireCurrent,
  ) async {
    requireCurrent();
    await _pdf.textSelectionDelegate.clearTextSelection();
    requireCurrent();
    _searcher?.resetTextSearch();
    _searchInput.clear();
    _update(() {
      _selection = _query = '';
      _selecting = false;
    });
    _hideControls();
    _readingFocus.requestFocus();
    final marked = await _pdfMarks.showCitation(
      document,
      page,
      ReadingMark(
        digest: citation.baseId,
        section: page.pageNumber - 1,
        range: (start: citation.start, end: citation.end),
        quote: citation.quote,
        style: ReadingMarkStyle.highlight,
      ),
    );
    if (!marked && mounted && _ready) _readerNotice('无法高亮此条 PDF 出处');
    return marked;
  }
}

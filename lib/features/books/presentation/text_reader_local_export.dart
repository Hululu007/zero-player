part of 'book_reader_page.dart';

extension _TextReaderLocalExport on _BookReaderPageState {
  Future<void> _exportRecoveredEdition() async {
    final edition = widget.workReading;
    final token = _token;
    if (edition == null || token == null || !edition.canExportPinned) return;
    bool visible() => mounted && !token.isCancelled && edition.canExportPinned;

    _stopAutomation();
    try {
      final format = await chooseOfflineBookExportFormat(
        context,
        BookKind.text,
        title: '另存选定版本',
        description: '按选定版本的目录组装全部章节。',
      );
      if (format == null || !visible()) return;
      final count = await edition.exportPinned(format, token, visible: visible);
      if (visible()) _readerNotice('已保存 $count 章');
    } on BookExportCancelled {
      return;
    } on RequestCancelled {
      return;
    } on BookExportCleanupFailure catch (error) {
      if (mounted) _readerNotice(error.message);
    } on BookExportInterrupted catch (error) {
      if (mounted) _readerNotice(error.message);
    } on FormatException catch (error) {
      if (visible()) _readerNotice(error.message);
    } on Exception {
      if (visible()) _readerNotice('暂时无法导出选定版本');
    }
  }

  Future<void> _exportImportedTextEdition(
    BuildContext dialog, {
    required BookChapter chapter,
    required String displayed,
    required ReadingRange range,
    required String draft,
    required CancellationToken token,
    required void Function(String) check,
  }) async {
    void validate() {
      if (!dialog.mounted) throw const RequestCancelled();
      check(draft);
    }

    validate();
    final chapterBody = await _books.store.text(widget.book, chapter);
    validate();
    if (chapterBody == null) throw const FormatException('该章的本地正文已移除');
    final rendered = _chapterPresentation(chapter.title, chapterBody);
    if (rendered.text != displayed || range.start < rendered.bodyStart) {
      throw const FormatException('无法把显示选区定位回 TXT 原件');
    }
    await _books.localBooks.exportTextRevision(
      book: widget.book,
      chapter: chapter,
      expectedBody: chapterBody,
      quote: displayed.substring(range.start, range.end),
      start: range.start - rendered.bodyStart + rendered.sourceStart,
      end: range.end - rendered.bodyStart + rendered.sourceStart,
      replacement: draft,
      token: token,
      check: validate,
    );
  }
}

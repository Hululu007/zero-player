part of 'rich_reader_page.dart';

extension _RichReaderCreative on _RichReaderState {
  Future<void> _openCreativeSelection(ReadingMark mark) async {
    if (!_markAllowed()) return;
    final repository = widget.repository;
    final book = widget.book;
    final vault = repository.store.vault;
    final private = vault.isPrivate(book.id);
    final session = private ? vault.captureSession() : null;
    final revisions = (
      _pdfRevision,
      _epubLinkRevision,
      _index,
      _policySnapshot,
    );
    void check(String text) {
      if (!mounted ||
          !_markAllowed() ||
          vault.isPrivate(book.id) != private ||
          revisions !=
              (_pdfRevision, _epubLinkRevision, _index, _policySnapshot) ||
          !repository.policy.textAllowed(text)) {
        throw const FormatException('来源、显示版本或阅读权限已变化');
      }
      if (session != null) vault.checkSession(session);
    }

    try {
      _stop();
      check(mark.quote);
      final file = widget.file;
      final version = (await sha256.bind(file.openRead()).first).toString();
      if (!mounted) return;
      check(mark.quote);
      final displayed = await _editableText(book, mark);
      if (!mounted) return;
      check(mark.quote);
      final anchor = VersionAnchor(
        baseId: version,
        chapterId: '${mark.section}',
        paragraphId: '${mark.range.start}:${mark.range.end}',
        displayVersion: versionTextDigest('$version\u0000${revisions.$4}'),
        paragraphDigest: versionTextDigest(mark.quote),
        start: mark.range.start,
        end: mark.range.end,
        quote: mark.quote,
      );
      await _showCreativeDraft(
        file,
        mark,
        displayed,
        BookCreativeDrafts(
          store: repository.store,
          book: book,
          selection: anchor,
          check: check,
          validateSource: () async {
            final current = (await sha256.bind(file.openRead()).first)
                .toString();
            check(mark.quote);
            if (current != version) throw const FormatException('原文件已变化，请重新打开');
          },
        ),
      );
    } on FormatException catch (error) {
      if (mounted && _markAllowed()) _readerNotice(error.message);
    } on Exception {
      if (mounted && _markAllowed()) _readerNotice('创意副本暂不可用');
    }
  }

  Future<void> _showCreativeDraft(
    File file,
    ReadingMark mark,
    String? displayed,
    BookCreativeDrafts drafts,
  ) {
    final repository = widget.repository;
    RichTextEdit edit(String draft) {
      final value = (
        section: mark.section,
        displayed: displayed!,
        quote: mark.quote,
        start: mark.range.start,
        end: mark.range.end,
        replacement: draft,
      );
      return _isPdf ? _pdfEditWithoutSelectionSpaces(value) : value;
    }

    void validate(BuildContext dialog, String draft) {
      if (!dialog.mounted) throw const RequestCancelled();
      if ((!_isPdf && _epubSource?.text != displayed) ||
          widget.file != file ||
          widget.book.id != drafts.book.id) {
        throw const FormatException('显示版本已变化，请重新选择');
      }
      drafts.check(draft);
    }

    return showBookCreativeDraft(
      context,
      drafts,
      location: _isPdf ? '第 ${mark.section + 1} 页' : '第 ${mark.section + 1} 章',
      accessChanges: Listenable.merge([
        repository.policy,
        repository.moduleChanges,
        repository.store.vault,
        widget.documentChanges,
      ]),
      confirmCopy: true,
      adopt: displayed == null || widget.adoptDraft == null
          ? null
          : (dialog, draft) => widget.adoptDraft!(
              dialog,
              edit(draft),
              () => validate(dialog, draft),
            ),
      adoptionMessage: '已采用到 ${drafts.book.documentFormat.toUpperCase()} 分支',
      exportDraft: displayed == null
          ? null
          : (dialog, draft) => _exportDocumentDraft(
              repository.localBooks,
              drafts.book,
              edit(draft),
              () => validate(dialog, draft),
            ),
      exportLabel: switch (drafts.book.documentFormat) {
        'pdf' => '另存修改版 PDF',
        'epub' => '另存修改版 EPUB',
        _ => '另存修改版 Kindle',
      },
    );
  }

  Future<String?> _editableText(Book book, ReadingMark mark) async {
    if (_isPdf) {
      if (book.documentFormat != 'pdf' ||
          widget.document != null && widget.document?.exportPdf == null) {
        return null;
      }
      return await _pdf.useDocument<String?>((document) async {
        if (document.isEncrypted ||
            mark.section < 0 ||
            mark.section >= document.pages.length) {
          return null;
        }
        final text =
            (await document.pages[mark.section].loadStructuredText()).fullText;
        return mark.matches(text) ? text : null;
      }, ensureLoaded: false);
    }
    final reflowExport = widget.document == null
        ? book.documentFormat == 'epub'
        : widget.document!.exportReflow != null;
    if (!reflowExport || mark.section != _index) {
      return null;
    }
    return _epubSource?.text;
  }

  Future<void> _exportDocumentDraft(
    LocalBookLibrary library,
    Book book,
    RichTextEdit edit,
    void Function() validate,
  ) {
    if (_isPdf) {
      if (widget.document?.exportPdf case final export?) {
        return export(edit, validate);
      }
      return library.exportPdfRevision(
        book: book,
        edit: edit,
        token: CancellationToken(),
        check: validate,
      );
    }
    if (widget.document?.exportReflow case final export?) {
      return export(edit, EpubSource.canonicalText, validate);
    }
    return library.exportEpubRevision(
      book: book,
      section: edit.section,
      displayed: edit.displayed,
      quote: edit.quote,
      start: edit.start,
      end: edit.end,
      replacement: edit.replacement,
      canonicalText: EpubSource.canonicalText,
      token: CancellationToken(),
      check: validate,
    );
  }
}

// Keep the spaces picked up by the selection handles in their original slots.
// The stored draft still refers to the exact selection shown by the reader.
RichTextEdit _pdfEditWithoutSelectionSpaces(RichTextEdit edit) {
  var start = edit.start;
  var end = edit.end;
  var from = 0;
  var to = edit.replacement.length;
  while (start < end && edit.displayed.codeUnitAt(start) == 0x20) {
    start++;
    if (from < to && edit.replacement.codeUnitAt(from) == 0x20) from++;
  }
  while (end > start && edit.displayed.codeUnitAt(end - 1) == 0x20) {
    end--;
    if (to > from && edit.replacement.codeUnitAt(to - 1) == 0x20) to--;
  }
  if (start == end) throw const FormatException('请选择需要改写的 PDF 文字');
  if (start == edit.start && end == edit.end) return edit;
  return (
    section: edit.section,
    displayed: edit.displayed,
    quote: edit.displayed.substring(start, end),
    start: start,
    end: end,
    replacement: edit.replacement.substring(from, to),
  );
}

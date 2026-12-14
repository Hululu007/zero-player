part of 'local_book_library.dart';

extension LocalBookPdfRevision on LocalBookLibrary {
  Future<void> exportPdfRevision({
    required Book book,
    required PdfTextEdit edit,
    required CancellationToken token,
    required void Function() check,
    ProtectedBookExport? output,
  }) async {
    await _useOriginal(book, token, (original, bytes, _, verifyOriginal) async {
      void validate() {
        verifyOriginal();
        check();
      }

      validate();
      if (original.format != 'pdf') {
        throw const FormatException('需要已登记的 PDF 原件');
      }
      final revised = await writePdfTextRevision(bytes, edit, validate);
      validate();
      final changed = edit.displayed.replaceRange(
        edit.start,
        edit.end,
        edit.replacement,
      );
      if (!policy.textAllowed(changed)) throw const ContentBlocked();
      final base = String.fromCharCodes(
        p.basenameWithoutExtension(original.filename).runes.take(85),
      );
      await (output ?? ProtectedBookExport()).saveBytes(
        '$base - 修改版${original.extension}',
        revised,
        'application/pdf',
        cancellation: token,
        validate: validate,
      );
    });
  }
}

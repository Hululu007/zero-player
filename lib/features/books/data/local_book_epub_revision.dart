part of 'local_book_library.dart';

extension LocalBookEpubRevision on LocalBookLibrary {
  Future<void> exportEpubRevision({
    required Book book,
    required int section,
    required String displayed,
    required String quote,
    required int start,
    required int end,
    required String replacement,
    required String Function(String) canonicalText,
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
      if (original.format != 'epub') {
        throw const FormatException('需要已登记的 EPUB 原件');
      }
      final revised = await writeEpubTextRevision(
        bytes: bytes,
        section: section,
        displayed: displayed,
        quote: quote,
        start: start,
        end: end,
        replacement: replacement,
        canonicalText: canonicalText,
        validateRevisedText: (changed) {
          validate();
          if (!policy.textAllowed(changed)) throw const ContentBlocked();
        },
      );
      validate();
      final base = String.fromCharCodes(
        p.basenameWithoutExtension(original.filename).runes.take(85),
      );
      await (output ?? ProtectedBookExport()).saveBytes(
        '$base - 修改版${original.extension}',
        revised,
        'application/epub+zip',
        cancellation: token,
        validate: validate,
      );
    });
  }
}

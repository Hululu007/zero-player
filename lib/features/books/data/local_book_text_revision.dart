part of 'local_book_library.dart';

extension LocalBookTextRevision on LocalBookLibrary {
  Future<void> exportTextRevision({
    required Book book,
    required BookChapter chapter,
    required String expectedBody,
    required String quote,
    required int start,
    required int end,
    required String replacement,
    required CancellationToken token,
    required void Function() check,
    ProtectedBookExport? output,
  }) async {
    if (replacement.trim().isEmpty ||
        replacement.length > BookCreativeDrafts.maxTextLength ||
        start < 0 ||
        end <= start ||
        end > expectedBody.length ||
        !versionTextBoundary(expectedBody, start) ||
        !versionTextBoundary(expectedBody, end) ||
        expectedBody.substring(start, end) != quote) {
      throw const FormatException('修改版的选区或正文无效');
    }
    await _useOriginal(book, token, (
      original,
      _,
      parsed,
      verifyOriginal,
    ) async {
      void validate() {
        verifyOriginal();
        check();
      }

      validate();
      final index = int.tryParse(chapter.uri.fragment);
      if (original.format != 'txt' ||
          index == null ||
          index < 0 ||
          index >= parsed.sections.length ||
          chapter.uri != book.uri.replace(fragment: '$index') ||
          parsed.sections[index].title != chapter.title ||
          parsed.sections[index].text != expectedBody) {
        throw const FormatException('选区无法与 TXT 原件对齐，请重新打开阅读器');
      }
      final modified = expectedBody.replaceRange(start, end, replacement);
      if (!policy.textAllowed(modified)) throw const ContentBlocked();
      final complete = [
        for (final (number, section) in parsed.sections.indexed)
          number == index ? modified : section.text,
      ];
      final bytes = utf8.encode('${complete.join('\n\n')}\n');
      if (bytes.length > maxLocalBookBytes) {
        throw const FormatException('修改版超出 TXT 大小限制');
      }
      final reopened = await parseTextBookOffThread(original.filename, bytes);
      if (reopened.sections.length != complete.length ||
          !reopened.sections.indexed.every(
            (row) =>
                row.$2.title == parsed.sections[row.$1].title &&
                row.$2.text == complete[row.$1].trim(),
          )) {
        throw const FormatException('修改会改变 TXT 的章节边界，请调整试写内容');
      }
      validate();
      final base = String.fromCharCodes(
        p.basenameWithoutExtension(original.filename).runes.take(85),
      );
      await (output ?? ProtectedBookExport()).saveBytes(
        '$base - 修改版${original.extension}',
        bytes,
        'text/plain',
        cancellation: token,
        validate: validate,
      );
    });
  }
}

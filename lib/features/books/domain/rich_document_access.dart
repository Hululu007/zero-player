import 'book.dart';
import 'pdf_reading_anchor.dart';

typedef RichDocumentPosition = ({
  int index,
  bool horizontal,
  int verticalPage,
  int? sourceOffset,
  double offset,
  double fraction,
  PdfReadingAnchor? pdfAnchor,
});
typedef RichDocumentNote = ({
  String id,
  int index,
  double fraction,
  int? sourceOffset,
  PdfReadingAnchor? pdfAnchor,
  String excerpt,
  String text,
});

typedef RichDocumentNoteLocation = ({
  int index,
  double fraction,
  int? sourceOffset,
  PdfReadingAnchor? pdfAnchor,
});

typedef RichTextEdit = ({
  int section,
  String displayed,
  String quote,
  int start,
  int end,
  String replacement,
});
typedef RichReflowExport =
    Future<void> Function(
      RichTextEdit edit,
      String Function(String) canonicalText,
      void Function() check,
    );
typedef RichPdfExport =
    Future<void> Function(RichTextEdit edit, void Function() check);
typedef RichDocumentQuestionSource = ({String digest, int bytes});

int? decodeRichSourceOffset(Object? value) =>
    value is int && value >= 0 && value <= 32 * 1024 * 1024 ? value : null;

/// Reading controls shared by the legacy and professional-document entries.
final class RichDocumentAccess {
  const RichDocumentAccess({
    required this.chapters,
    required this.isAllowed,
    required this.loadPosition,
    required this.savePosition,
    required this.loadNotes,
    required this.addNote,
    required this.deleteNote,
    this.searchable = true,
    this.password,
    this.exportReflow,
    this.exportPdf,
    this.readOnly = false,
    this.questionSource,
  });

  final List<BookChapter> chapters;
  final bool Function() isAllowed;
  final bool searchable;
  final bool readOnly;
  final RichDocumentQuestionSource? questionSource;
  final String? password;
  final RichReflowExport? exportReflow;
  final RichPdfExport? exportPdf;
  final Future<RichDocumentPosition?> Function() loadPosition;
  final Future<void> Function(RichDocumentPosition) savePosition;
  final Future<List<RichDocumentNote>> Function() loadNotes;
  final Future<void> Function(
    RichDocumentNoteLocation location,
    String excerpt,
    String text,
  )
  addNote;
  final Future<void> Function(String id) deleteNote;
}

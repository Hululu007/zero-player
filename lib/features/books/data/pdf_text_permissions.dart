import 'package:pdfrx/pdfrx.dart';

/// PDFium returns the raw PDF 32000-1 Table 22 flags. Text copying is bit 5.
bool pdfAllowsTextCopy(PdfPermissions? permissions) =>
    permissions == null || (permissions.permissions & (1 << 4)) != 0;

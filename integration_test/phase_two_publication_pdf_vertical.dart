part of 'phase_two_publication_pdf_revision_test.dart';

const _verticalQuote = '乙灯犹明旧事仍在\n甲灯未灭旧事仍在';
const _verticalDraft = '甲灯犹明旧事仍在\n乙灯未灭旧事仍在';
const _verticalOriginal = '留存竹影春风过\n$_verticalQuote';
const _verticalPdfEdit = (
  quote: _verticalQuote,
  draft: _verticalDraft,
  page: '留存竹影春风过\n$_verticalDraft',
);

Future<void> _verifyVerticalPdfWriter() async {
  await pdfrxFlutterInitialize();
  final raw = verticalReadingPdfFixture();
  final before = sha256.convert(raw);
  expect(await _columnFirstPage(raw), _verticalOriginal);
  final patch = _pdfPatch(0, _verticalOriginal, _verticalQuote, _verticalDraft);
  expect(await verifyPdfEditionPatches(raw, [patch], () {}), 3);
  final revised = await buildPdfEdition(raw, [patch], () {}, includeText: true);
  expect(revised.pageTexts, [_verticalPdfEdit.page, _pdfSecond, _pdfThird]);
  expect(await _columnFirstPage(revised.bytes), _verticalPdfEdit.page);
  expect(sha256.convert(raw), before);

  // Move the middle column into the right column without changing PDF offsets.
  final source = latin1.decode(raw);
  expect('415 720 Tm'.allMatches(source), hasLength(1));
  final overlap = Uint8List.fromList(
    latin1.encode(source.replaceFirst('415 720 Tm', '479 720 Tm')),
  );
  final overlapText = await _columnFirstPage(overlap);
  expect(overlapText, contains('乙灯犹明旧事仍在'));
  expect(overlapText, contains('甲灯未灭旧事仍在'));
  final both = overlapText.substring(overlapText.indexOf('\n') + 1);
  final doubled = _pdfPatch(0, overlapText, both, both.replaceFirst('旧', '留'));
  await expectLater(
    verifyPdfEditionPatches(overlap, [doubled], () {}),
    throwsFormatException,
  );
  debugPrint('ZP_PDF_VERTICAL_NATIVE_WRITER_VERIFIED');
}

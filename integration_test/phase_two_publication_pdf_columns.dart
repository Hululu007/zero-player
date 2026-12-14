part of 'phase_two_publication_pdf_revision_test.dart';

const _columnQuote = 'Last old\nFirst old';
const _columnDraft = 'Last new\nFirst new';
const _columnPage =
    'West notes\nFirst old\n$_columnQuote\nEast note KEEP\nEast summary';
const _columnRevision =
    'West notes\nFirst old\n$_columnDraft\nEast note KEEP\nEast summary';
const _columnPdfEdit = (
  quote: _columnQuote,
  draft: _columnDraft,
  page: _columnRevision,
);

Uint8List _pdfColumnFixture({
  int firstX = 48,
  int nextX = 337,
  int nextTop = 744,
  int? laterX,
}) => Uint8List.fromList(
  samplePdf(
    firstPageContent:
        'BT /F1 18 Tf $firstX 744 Td (West notes) Tj ET\n'
        'BT /F1 18 Tf $firstX 704 Td (First old) Tj ET\n'
        '0.2 0.4 0.7 rg BT /F2 18 Tf $firstX 664 Td (Last old) Tj ET\n'
        '0 g BT /F1 18 Tf $nextX $nextTop Td (First old) Tj ET\n'
        'BT /F1 18 Tf ${laterX ?? nextX} 700 Td (East note KEEP) Tj ET\n'
        'BT /F1 18 Tf $nextX 660 Td (East summary) Tj ET\n'
        'q 0.6 G 0.7 w 298 635 m 298 780 l S Q',
    secondPageText: _pdfSecond,
    thirdPageText: _pdfThird,
    splitTextObjects: true,
  ),
);

Future<String> _columnFirstPage(Uint8List raw) async {
  final pdf = await PdfDocument.openData(raw);
  try {
    return (await pdf.pages.first.loadStructuredText()).fullText;
  } finally {
    await pdf.dispose();
  }
}

Future<void> _verifyPdfColumnWriter() async {
  await pdfrxFlutterInitialize();
  for (final (firstX, nextX) in [(48, 337), (337, 48)]) {
    final raw = _pdfColumnFixture(firstX: firstX, nextX: nextX);
    final source = await _columnFirstPage(raw);
    debugPrint('ZP_PDF_COLUMNS_SOURCE ${jsonEncode(source)}');
    expect(source, _columnPage);
    final digest = sha256.convert(raw);
    final patch = _pdfPatch(0, source, _columnQuote, _columnDraft);
    expect(await verifyPdfEditionPatches(raw, [patch], () {}), 3);
    final output = await buildPdfEdition(
      raw,
      [patch],
      () {},
      includeText: true,
    );
    expect(output.pageTexts, [_columnRevision, _pdfSecond, _pdfThird]);
    expect(await _columnFirstPage(output.bytes), _columnRevision);
    expect(sha256.convert(raw), digest);
  }
  await _verifyInvalidColumnEdits();
  debugPrint('ZP_PDF_COLUMNS_NATIVE_WRITER_VERIFIED');
}

Future<void> _verifyInvalidColumnEdits() async {
  final overlap = _pdfColumnFixture(nextX: 88, nextTop: 729);
  final overlapText = await _columnFirstPage(overlap);
  expect(overlapText, contains(_columnQuote));
  final back = _pdfColumnFixture(laterX: 100);
  final backText = await _columnFirstPage(back);
  const backQuote = '$_columnQuote\nEast note KEEP';
  expect(backText, contains(backQuote));
  final raw = _pdfColumnFixture();
  final text = await _columnFirstPage(raw);
  for (final (bytes, patch) in [
    (overlap, _pdfPatch(0, overlapText, _columnQuote, _columnDraft)),
    (back, _pdfPatch(0, backText, backQuote, '$_columnDraft\nEast note NEW')),
    (raw, _pdfPatch(0, text, _columnQuote, 'Last new First new')),
    (
      raw,
      _pdfPatch(
        0,
        text,
        _columnQuote,
        'This text cannot fit inside the original line\nFirst new',
      ),
    ),
  ]) {
    await expectLater(
      buildPdfEdition(bytes, [patch], () {}),
      throwsFormatException,
    );
  }
  final missingGlyph = _pdfPatch(0, text, _columnQuote, 'Last 燧ew\nFirst new');
  final fontFailure = throwsA(
    isA<FormatException>().having(
      (error) => error.message,
      'message',
      '页面字体无法准确写出这段文字',
    ),
  );
  await expectLater(
    verifyPdfEditionPatches(raw, [missingGlyph], () {}),
    fontFailure,
  );
  await expectLater(buildPdfEdition(raw, [missingGlyph], () {}), fontFailure);
}

VoidCallback _mockPdfColumnDocuments(_PdfBranchPicker files) {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const output = MethodChannel('zero_player/platform');
  const input = MethodChannel('zero_player/publications_files');
  File? target;
  Uint8List? bytes;
  messenger.setMockMethodCallHandler(output, (call) async {
    final args = call.arguments as Map;
    switch (call.method) {
      case 'chooseProtectedBookExport':
        expect(target, isNull);
        target = files.destination(args['name'] as String);
        return true;
      case 'writeProtectedBookExport':
        expect(target, isNotNull);
        bytes = await File(args['path'] as String).readAsBytes();
        return null;
      case 'finishProtectedBookExport':
        final commit = args['commit'] == true;
        if (commit) await target!.writeAsBytes(bytes!, flush: true);
        target = null;
        bytes = null;
        return commit;
      case 'cancelProtectedBookExport':
        target = null;
        bytes = null;
        return null;
      default:
        throw MissingPluginException();
    }
  });
  var read = false;
  messenger.setMockMethodCallHandler(input, (call) async {
    switch (call.method) {
      case 'choose':
        read = false;
        return {'name': 'Manual.zpwork', 'size': await files.work.length()};
      case 'read':
        if (read) return Uint8List(0);
        read = true;
        return files.work.readAsBytes();
      case 'release':
        return null;
      default:
        throw MissingPluginException();
    }
  });
  return () {
    messenger.setMockMethodCallHandler(input, null);
    messenger.setMockMethodCallHandler(output, null);
  };
}

Future<void> _recordColumnFiles(
  _PdfBranchPicker files, {
  required String key,
}) async {
  if (!Platform.isAndroid ||
      !const bool.fromEnvironment('CAPTURE_PDF_COLUMNS')) {
    return;
  }
  final evidence = <String, String>{};
  for (final name in [
    'original.PDF',
    'edition.PDF',
    'Manual.zpwork',
    'edition.txt',
    'edition.md',
  ]) {
    final file = File(p.join(files.directory.path, name));
    evidence[name] = base64Encode(await file.readAsBytes());
  }
  final binding = IntegrationTestWidgetsFlutterBinding.instance;
  binding.reportData = {...?binding.reportData, key: evidence};
}

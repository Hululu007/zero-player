part of 'phase_two_android_publication_saf_test.dart';

final class _SafSample {
  const _SafSample({
    required this.id,
    required this.sourceName,
    required this.format,
    required this.raw,
    required this.quote,
    required this.draft,
    required this.replacement,
    this.outerZip,
    this.memberPath,
  });

  final String id, sourceName, quote, draft, replacement;
  final PublicationFormat format;
  final List<int> raw;
  final List<int>? outerZip;
  final String? memberPath;

  String get formatLabel => format.isKindle ? 'Kindle' : format.label;
  String get originalDigest => sha256.convert(raw).toString();
}

List<_SafSample> _samples() {
  const member = 'books/SafTrail.AZW3';
  final kindle = sampleKindle(kf8: true);
  final zip = ZipEncoder().encode(
    Archive()..addFile(ArchiveFile(member, kindle.length, kindle)),
  );
  return [
    _SafSample(
      id: 'epub',
      sourceName: 'SafHarbor.EPUB',
      format: PublicationFormat.epub,
      raw: _epubFixture(),
      quote: '中文正文',
      draft: '初稿航线',
      replacement: '校订航线',
    ),
    _SafSample(
      id: 'pdf',
      sourceName: 'SafManual.PDF',
      format: PublicationFormat.pdf,
      raw: samplePdf(secondPageText: 'A second page stays offline.'),
      quote: 'Technical',
      draft: 'Draft',
      replacement: 'Edited',
    ),
    _SafSample(
      id: 'zip',
      sourceName: 'SafTrail.ZIP',
      format: PublicationFormat.azw3,
      raw: kindle,
      outerZip: zip,
      memberPath: member,
      quote: '电子书格式测试正文',
      draft: '草稿路线说明',
      replacement: '校订路线说明',
    ),
  ];
}

List<int> _epubFixture() {
  const mime = 'application/epub+zip';
  const xhtml = 'http://www.w3.org/1999/xhtml';
  final resources = ZipDecoder().decodeBytes(sampleEpub());
  final epub = Archive()
    ..addFile(ArchiveFile.noCompress('mimetype', mime.length, mime.codeUnits));
  final entries = {
    'META-INF/container.xml':
        '<container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">'
        '<rootfiles><rootfile full-path="OEBPS/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>',
    'OEBPS/book.opf':
        '<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="work">'
        '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="work">urn:example:saf-harbor</dc:identifier>'
        '<dc:title>安全港样书</dc:title><dc:language>zh</dc:language><meta property="dcterms:modified">2026-11-27T00:00:00Z</meta></metadata>'
        '<manifest><item id="a" href="chapter.xhtml" media-type="application/xhtml+xml" properties="svg"/>'
        '<item id="b" href="appendix.xhtml" media-type="application/xhtml+xml"/>'
        '<item id="n" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>'
        '<item id="p" href="picture.png" media-type="image/png"/><item id="s" href="style.css" media-type="text/css"/></manifest>'
        '<spine><itemref idref="a"/><itemref idref="b"/></spine></package>',
    'OEBPS/chapter.xhtml':
        '<html xmlns="$xhtml"><head><title>第一章</title><link rel="stylesheet" href="style.css"/></head>'
        '<body><h1>第一章</h1><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 40"><text x="5" y="25">Harbor map</text></svg>'
        '<p>中文正文</p><img src="picture.png" alt="航线图"/><p>阅读示例文字，保留章节内的分页及位置。</p></body></html>',
    'OEBPS/appendix.xhtml':
        '<html xmlns="$xhtml"><head><title>附录</title></head><body><p>附录仍与原件一致。</p></body></html>',
    'OEBPS/nav.xhtml':
        '<html xmlns="$xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>目录</title></head>'
        '<body><nav epub:type="toc"><ol><li><a href="chapter.xhtml">第一章</a></li><li><a href="appendix.xhtml">附录</a></li></ol></nav></body></html>',
  };
  for (final entry in entries.entries) {
    epub.addFile(ArchiveFile.string(entry.key, entry.value));
  }
  epub.addFile(resources.findFile('OEBPS/picture.png')!);
  epub.addFile(resources.findFile('OEBPS/style.css')!);
  return ZipEncoder().encode(epub);
}

Future<void> _stageFixture(
  WidgetTester tester,
  _SafSample sample,
  Directory files,
) async {
  final bytes = sample.outerZip ?? sample.raw;
  await File(
    p.join(files.path, sample.sourceName),
  ).writeAsBytes(bytes, flush: true);
  debugPrintSynchronously(
    'ZP_SAF_FIXTURE ${jsonEncode({'sample': sample.id, 'name': sample.sourceName, 'format': sample.format.name, 'inputSha256': sha256.convert(bytes).toString(), 'originalSha256': sample.originalDigest})}',
  );
  _action(sample, 'seed');
  await _awaitAck(tester, files, sample, 'seed');
}

Future<void> _checkOriginal(
  _SafLibrary library,
  PublicationHolding holding,
  _SafSample sample,
) async {
  expect(holding.resident, isTrue);
  expect(holding.format, sample.format);
  expect(holding.digest, sample.originalDigest);
  expect(await library.file(holding).readAsBytes(), sample.raw);
  if (sample.outerZip case final zip?) {
    expect(holding.hasWorkArchive, isTrue);
    final archives = library.services.publications.library.workArchives;
    await archives.use(holding.id, (archive) async {
      expect(archive, isNotNull);
      expect(archive!.reference.memberPath, sample.memberPath);
      expect(await archive.file.readAsBytes(), zip);
    });
  }
}

Future<RichWorkHistory> _seedHistory(
  _SafLibrary library,
  PublicationHolding holding,
  _SafSample sample,
) async {
  final module = library.services.publications;
  final token = CancellationToken();
  final opened = await module.library.open(holding, token);
  try {
    final session = module.library.editionsFor(opened);
    final displayed = await _chapterText(
      sample.format,
      await opened.file.readAsBytes(),
    );
    final offset = displayed.indexOf(sample.quote);
    expect(offset, greaterThanOrEqualTo(0));
    final first = await session.adopt(
      (
        section: 0,
        displayed: displayed,
        quote: sample.quote,
        start: offset,
        end: offset + sample.quote.length,
        replacement: sample.draft,
      ),
      newName: _branch,
      visible: token.check,
    );
    final second = await session.adopt(
      (
        section: 0,
        displayed: displayed,
        quote: sample.quote,
        start: offset,
        end: offset + sample.quote.length,
        replacement: sample.replacement,
      ),
      branch: first.named(_branch),
      visible: token.check,
    );
    final noted = await session.saveStory(
      second.named(_branch),
      0,
      const BookStoryEntry(
        kind: BookStoryEntryKind.fact,
        subject: '馆藏',
        property: '目录',
        content: _fact,
      ),
      visible: token.check,
    );
    final branch = noted.named(_branch);
    final entry = noted.view(branch.head).facts.values.single.entry;
    final locked = await session.saveStory(
      branch,
      0,
      entry,
      expected: entry.digest,
      locked: true,
      visible: token.check,
    );
    expect(locked.revisions, hasLength(4));
    return locked;
  } finally {
    await module.space.unlease(opened.lease);
  }
}

Future<String> _chapterText(PublicationFormat format, Uint8List data) async {
  if (format == PublicationFormat.pdf) {
    await pdfrxFlutterInitialize();
    final document = await PdfDocument.openData(data);
    try {
      return (await document.pages.first.loadStructuredText()).fullText;
    } finally {
      await document.dispose();
    }
  }
  final sections = format.isKindle
      ? (await readKindleBookOffThread(data)).sections
      : await readRichEpubOffThread(data);
  return EpubSource(sections.first.html).text;
}

part of 'epub_revision_test.dart';

const _mainBranch = '出航分支';
const _alternateBranch = '回港分支';
const _firstEdit = 'A revised crossing 😊';
const _secondEdit = 'Different arrival 😀';
const _lockedFact = '双灯表示船只已经抵达。';

Future<void> _workEditionPackage({bool retainZip = false}) async {
  final source = MobileAppFixture();
  await source.initialize();
  addTearDown(source.dispose);
  final original = File('${source.directory.path}/海岬.EPUB');
  final raw = _fixtureEpub(nested: true);
  await original.writeAsBytes(raw);
  final module = source.services.publications;
  final zip = retainZip ? await _retainedEpubZip(source.directory, raw) : null;
  if (zip == null) {
    await module.workflow.importLocal(original);
  } else {
    final entry = (await PublicationZip.inspect(
      zip,
    )).firstWhere((item) => item.path == '书籍/海岬.EPUB');
    await module.workflow.importLocalWithArchive(
      PublicationLocalDocument.external(zip),
      entry,
    );
  }
  final holding = (await module.library.holdings()).single;
  final token = CancellationToken();
  final opened = await module.library.open(holding, token);
  final session = module.library.editionsFor(opened);
  final history = await _composeEdition(session, raw);
  for (final backup in [
    await module.output.backup.encode(),
    await BackupService(source.services.books.store.db).export(),
  ]) {
    expect(backup, isNot(contains(_firstEdit)));
    expect(backup, isNot(contains(_lockedFact)));
  }
  await module.space.unlease(opened.lease);
  final archive = File('${source.directory.path}/海岬.zpwork');
  await PublicationOutput(
    module.library,
    module.output.backup,
    exporter: _editionSaveAt(archive),
  ).exportWork(holding);
  final work = await PublicationWorkFile.read(archive, token, token.check);
  expect(work.editions?.toJson(), history.toJson());
  expect(await sha256.bind(original.openRead()).first, sha256.convert(raw));
  final zipDigest = zip == null
      ? null
      : await sha256.bind(zip.openRead()).first;
  final storedZip = await module.library.workArchives.use(
    holding.id,
    (attached) async => attached?.file,
  );
  await original.delete();
  if (zip != null) await zip.delete();
  await source.services.close();
  await opened.file.delete();
  if (storedZip != null) await storedZip.delete();

  final target = MobileAppFixture();
  await target.initialize();
  addTearDown(target.dispose);
  final restoring = target.services.publications;
  final workflow = restoring.workflow;
  final backup = restoring.output.backup;
  final preview = await workflow.previewWork(
    PublicationLocalDocument.external(archive),
    backup,
  );
  expect(preview.original.filename, '海岬.EPUB');
  expect(preview.original.digest, sha256.convert(raw).toString());
  expect(preview.branches, 2);
  expect(preview.revisions, history.revisions.length);
  expect(preview.archive?.original.digest, zipDigest?.toString());
  expect(await restoring.library.holdings(), isEmpty);
  final saved = await archive.readAsBytes();
  final damaged = Uint8List.fromList(saved)..[saved.length - 1] ^= 1;
  await archive.writeAsBytes(damaged);
  await expectLater(
    workflow.restoreWork(preview, backup),
    throwsFormatException,
  );
  expect(await restoring.library.holdings(), isEmpty);
  await archive.writeAsBytes(saved);
  await _rejectEditionQuota(workflow, preview, backup, work.payloadBytes);
  await workflow.restoreWork(preview, backup);
  if (zipDigest != null) {
    final copy = File('${target.directory.path}/还原.ZIP');
    await PublicationOutput(
      restoring.library,
      backup,
      exporter: _editionSaveAt(copy),
    ).exportStoredArchive((await restoring.library.holdings()).single);
    expect(await sha256.bind(copy.openRead()).first, zipDigest);
  }
  await _verifyRestoredEditions(target, archive, raw, history);
}

Future<File> _retainedEpubZip(Directory directory, Uint8List epub) {
  final archive = Archive()
    ..addFile(ArchiveFile('书籍/海岬.EPUB', epub.length, epub))
    ..addFile(ArchiveFile.string('README.txt', '合成示例。'));
  return File(
    '${directory.path}/下载原包.ZIP',
  ).writeAsBytes(ZipEncoder().encode(archive));
}

Future<void> _rejectEditionQuota(
  PublicationWorkflow workflow,
  PublicationWorkPreview preview,
  PublicationBackup backup,
  int payloadBytes,
) async {
  const limit = 64 << 20;
  await workflow.space.setLimit(limit);
  final owner = newPublicationId();
  final reserved = limit - payloadBytes + 1;
  await workflow.space.reserve(owner, reserved);
  try {
    await expectLater(
      workflow.restoreWork(preview, backup),
      throwsA(
        isA<PublicationFailure>().having(
          (error) => error.problem,
          'problem',
          PublicationProblem.space,
        ),
      ),
    );
    expect(await workflow.library.holdings(), isEmpty);
    expect((await workflow.space.usage()).reserved, reserved);
  } finally {
    await workflow.space.release(owner);
  }
}

Future<RichWorkHistory> _composeEdition(
  PublicationEditionSession session,
  Uint8List source,
) async {
  final sections = readRichEpub(source);
  RichTextEdit edit(int section, String quote, String replacement) =>
      _epubEdit(sections, section, quote, replacement);
  var visibleChecks = 0;
  await expectLater(
    session.adopt(
      edit(0, _quote, 'Abandoned change'),
      newName: '取消的分支',
      visible: () {
        if (++visibleChecks == 2) throw const RequestCancelled();
      },
    ),
    throwsA(isA<RequestCancelled>()),
  );
  expect((await session.history()).branches, isEmpty);
  final first = await session.adopt(
    edit(0, _quote, _firstEdit),
    newName: _mainBranch,
    visible: () {},
  );
  final firstVersion = first.named(_mainBranch).head!;
  final forked = await session.fork(_alternateBranch, firstVersion, () {});
  expect(forked.revisions.length, 1);
  await session.adopt(
    edit(0, 'Alpha', 'Morning'),
    branch: forked.named(_mainBranch),
    visible: () {},
  );
  final after = await session.history();
  final next = await session.adopt(
    edit(1, 'Original ending.', _secondEdit),
    branch: after.named(_mainBranch),
    visible: () {},
  );
  final beforeStory = await session.saveStory(
    next.named(_mainBranch),
    1,
    const BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '双灯',
      property: '含义',
      content: _lockedFact,
      checked: true,
    ),
    visible: () {},
  );
  final branch = beforeStory.named(_mainBranch);
  final fact = beforeStory.view(branch.head).facts.values.single;
  return session.saveStory(
    branch,
    fact.section,
    fact.entry,
    expected: fact.entry.digest,
    locked: true,
    visible: () {},
  );
}

Future<void> _verifyRestoredEditions(
  MobileAppFixture target,
  File archive,
  Uint8List raw,
  RichWorkHistory expected,
) async {
  final module = target.services.publications;
  final item = (await module.library.holdings()).single;
  final token = CancellationToken();
  final opened = await module.library.open(item, token);
  final session = module.library.editionsFor(opened);
  try {
    final history = await session.history();
    expect(history.toJson(), expected.toJson());
    final head = history.named(_mainBranch).head!;
    final earlier = history.named(_alternateBranch).head!;
    final older = await session.build(earlier, token.check);
    final edited = await session.build(head, token.check);
    expect(older.richSections!.last, readRichEpub(raw).last);
    expect(
      EpubSource.canonicalText(older.richSections!.first.html),
      contains('Alpha $_quote stopBeta $_firstEdit tail'),
    );
    expect(
      EpubSource.canonicalText(edited.richSections!.first.html),
      contains('Morning $_quote stopBeta $_firstEdit tail'),
    );
    expect(edited.richSections!.last.text, contains(_secondEdit));
    expect(history.view(earlier).facts, isEmpty);
    expect(history.view(head).facts.values.single.entry.locked, isTrue);
    expect(await opened.file.readAsBytes(), raw);
    final original = await module.library.originalFilename(item, opened);
    final bad = File('${archive.parent.path}/mismatched.zpwork');
    await _writeMismatchedEdition(bad, opened, archive, token);
    await expectLater(
      module.workflow.previewWork(
        PublicationLocalDocument.external(bad),
        module.output.backup,
      ),
      throwsFormatException,
    );
    expect(original, '海岬.EPUB');
    final updated = await session.fork('恢复后另开', head, token.check);
    final duplicate = await module.workflow.previewWork(
      PublicationLocalDocument.external(archive),
      module.output.backup,
    );
    expect(duplicate.alreadyInLibrary, isTrue);
    await module.workflow.restoreWork(duplicate, module.output.backup);
    expect((await session.history()).toJson(), updated.toJson());
    await _rejectDivergedBranch(target, opened, archive, updated, token);
    final blocked = File('${target.directory.path}/撤权时不落盘.EPUB');
    final exporter = ProtectedBookExport(
      android: false,
      chooseLocation: (_) async {
        await target.services.settings.update({'publicationsEnabled': false});
        await target.services.syncPublicationModule();
        return blocked.path;
      },
      temporaryDirectory: () async => target.directory,
    );
    await expectLater(
      PublicationOutput(
        module.library,
        module.output.backup,
        exporter: exporter,
      ).exportEdition(item, session, head, '应撤销的版本', token.check),
      throwsA(anyOf(isA<RequestCancelled>(), isA<PublicationFailure>())),
    );
    expect(await blocked.exists(), isFalse);
    expect(session.allowed, isFalse);
  } finally {
    await module.space.unlease(opened.lease);
  }
}

Future<void> _rejectDivergedBranch(
  MobileAppFixture target,
  PublicationOpened opened,
  File archive,
  RichWorkHistory history,
  CancellationToken token,
) async {
  final work = await PublicationWorkFile.read(archive, token, token.check);
  final base = RichWorkHistory.empty(work.original.digest).create(_mainBranch);
  final patch = RichWorkPatch.fromEdit(
    _epubEdit(
      readRichEpub(await opened.file.readAsBytes()),
      0,
      _quote,
      'Unrelated branch',
    ),
  );
  final conflicting = File('${target.directory.path}/diverged.zpwork');
  await PublicationWorkFile.write(
    target: conflicting,
    source: opened.file,
    original: work.original,
    backup: work.backup,
    drafts: work.drafts,
    editions: base.adopt(base.named(_mainBranch), patch),
    check: token.check,
  );
  final module = target.services.publications;
  final backup = module.output.backup;
  final preview = await module.workflow.previewWork(
    PublicationLocalDocument.external(conflicting),
    backup,
  );
  await expectLater(
    module.workflow.restoreWork(preview, backup),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('已有不同的同名分支'),
      ),
    ),
  );
  expect(
    (await module.library.readEditionHistory(opened.book)).toJson(),
    history.toJson(),
  );
  expect(
    (await module.library.holdings()).single.hasWorkArchive,
    work.archive != null,
  );
}

Future<void> _writeMismatchedEdition(
  File target,
  PublicationOpened opened,
  File valid,
  CancellationToken token,
) async {
  final archive = await PublicationWorkFile.read(valid, token, token.check);
  final base = RichWorkHistory.empty(archive.original.digest).create('错配底本');
  final wrong = RichWorkPatch.fromEdit((
    section: 0,
    displayed: 'Wrong base',
    quote: 'Wrong',
    start: 0,
    end: 5,
    replacement: 'Proof mismatch',
  ));
  final history = base.adopt(base.named('错配底本'), wrong);
  await PublicationWorkFile.write(
    target: target,
    source: opened.file,
    original: archive.original,
    backup: archive.backup,
    drafts: archive.drafts,
    editions: history,
    check: token.check,
  );
}

RichTextEdit _epubEdit(
  List<RichSection> sections,
  int section,
  String quote,
  String replacement,
) {
  final displayed = EpubSource.canonicalText(sections[section].html);
  final start = displayed.lastIndexOf(quote);
  expect(start, isNonNegative);
  return (
    section: section,
    displayed: displayed,
    quote: quote,
    start: start,
    end: start + quote.length,
    replacement: replacement,
  );
}

ProtectedBookExport _editionSaveAt(File path) => ProtectedBookExport(
  android: false,
  chooseLocation: (_) async => path.path,
  temporaryDirectory: () async => path.parent,
);

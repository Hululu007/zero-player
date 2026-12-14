part of 'phase_two_work_edition_test.dart';

const _storyCandidateQuote = '信物在船尾😊';
const _storyCandidateRange = '$_storyCandidateQuote，乙也说$_storyCandidateQuote';
const _storyOutside = '上一段与本次候选无关。';
const _storyFuture = '未来卷的信使身份。';
const _lockedStory = '信物在岸上。';
const _acceptedStory = '信物在船尾。';

Future<void> _workStoryCandidatesRoute(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('zero-story-candidates-');
  final calls = <String>[];
  final services = AppServices.scoped(
    root,
    AppDatabase.memory(),
    configuredBookAssistant: BookConfiguredAssistant(
      completeLocally: (request, _, token) async {
        token.check();
        calls.add(request.jsonBody);
        return chatCompletionFixture(_storyCandidateReply());
      },
    ),
  );
  final counters = PerformanceCounters.enabled;
  final useInput = Platform.isAndroid && !tester.testTextInput.isRegistered;
  const platform = MethodChannel('zero_player/platform');
  try {
    if (Platform.isAndroid) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(platform, (
        call,
      ) async {
        if (call.method == 'isMetered') return false;
        throw MissingPluginException();
      });
    }
    if (useInput) tester.testTextInput.register();
    await _prepareTrialShelf(services);
    final (book, chapters) = await _seedBook(
      services,
      secondBody:
          '$_storyOutside\n\n$_trialParagraph\n\n$_storyCandidateRange。',
      thirdBody: _storyFuture,
    );
    final variants = BookChapterVariants(services.books, book, chapters[1]);
    final token = CancellationToken();
    final branch = await _lockStoryForCandidates(variants, token);
    final grant = await _bindCandidateService(services);
    await _openLiveWorkTrial(tester, services, book, branch.count);
    if (Platform.isAndroid) _resumeTrialFixture(tester);
    PerformanceCounters.enabled = true;
    final requests = PerformanceCounters.snapshot()['network.started'] ?? 0;
    final exact = await _openCandidateRequest(tester, select: true);
    expect(_guideMessage(exact), contains(_storyCandidateRange));
    expect(_guideMessage(exact), endsWith(BookStoryCandidate.outputContract));
    for (final unselected in [
      _storyOutside,
      _storyFuture,
      _trialParagraph,
      _lockedStory,
    ]) {
      expect(_guideMessage(exact), isNot(contains(unselected)));
    }
    expect(calls, isEmpty);
    await _tapActiveTrial(tester, '确认执行一次');
    await _openStoryCandidateReview(tester);
    expect(calls, [exact]);
    expect(find.textContaining('与锁定设定可能冲突').hitTestable(), findsOneWidget);
    expect(await variants.workBranches(token), [branch]);
    await services.externalSharingPolicy.setConsent(grant, false);
    await _until(
      tester,
      () => find.text('核对候选设定').hitTestable().evaluate().isEmpty,
    );
    await tester.pump(const Duration(milliseconds: 350));
    expect(await variants.workBranches(token), [branch]);
    final replay = await _openCandidateRequest(tester, select: false);
    expect(replay, exact);
    await _tapActiveTrial(tester, '读取已保存结果');
    await _openStoryCandidateReview(tester);
    await _saveOneCandidate(tester);
    await _assertStoryCandidateSaved(variants, branch, token);
    expect(calls, [exact]);
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, requests);
    debugPrintSynchronously(
      'ZP_STORY_CANDIDATES_CONSENT_AND_EVIDENCE_VERIFIED',
    );
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    if (useInput) tester.testTextInput.unregister();
    if (Platform.isAndroid) {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        platform,
        null,
      );
    }
    PerformanceCounters.enabled = counters;
    await services.close();
    await root.delete(recursive: true);
  }
}

String _storyCandidateReply() => jsonEncode([
  for (final (number, viewpoint) in ['', '乙'].indexed)
    {
      'subject': '信物',
      'property': '归属',
      'content': _acceptedStory,
      'perspective': viewpoint,
      'quote': _storyCandidateQuote,
      'occurrence': number + 1,
    },
]);

Future<BookWorkBranch> _lockStoryForCandidates(
  BookChapterVariants variants,
  CancellationToken token,
) async {
  final branch = (await variants.workBranches(token)).single;
  final work = await variants.saveWorkStoryEntry(
    expected: branch,
    chapterId: variants.chapter.id,
    entryDigest: null,
    token: token,
    entry: const BookStoryEntry(
      kind: BookStoryEntryKind.fact,
      subject: '信物',
      property: '归属',
      content: _lockedStory,
      checked: true,
    ),
  );
  final story = await variants.workStory(
    work.id,
    work.head!,
    token,
    firstChapterId: variants.chapter.id,
    lastChapterId: variants.chapter.id,
  );
  final entry = story.notes.single.entry;
  return variants.lockWorkStoryEntry(
    expected: work,
    chapterId: variants.chapter.id,
    id: entry.id,
    entryDigest: entry.digest,
    locked: true,
    token: token,
  );
}

Future<ExternalSharingTarget> _bindCandidateService(
  AppServices services,
) async {
  final rewrite = await _bindTrialService(services);
  final service = (await services.modelServices.list()).single;
  final bindings = ModelSceneBindings(services.modelServices);
  await bindings.assign(
    scene: ModelScene.memoryReview,
    mode: ModelBindingMode.service,
    previous: await bindings.load(() {}),
    service: service,
    check: () {},
  );
  final policy = services.externalSharingPolicy;
  await policy.load();
  await policy.setConsent(rewrite, true);
  return ExternalSharingTarget(
    endpoint: _trialEndpoint,
    serviceId: service.id,
    purpose: ExternalSharingPurpose.memoryReview,
  );
}

Future<String> _openCandidateRequest(
  WidgetTester tester, {
  required bool select,
}) async {
  if (select) {
    await _selectLastQuote(
      tester,
      find.textContaining(_storyCandidateRange, findRichText: true),
      _storyCandidateRange,
      '记录设定依据',
    );
  }
  await _tapActiveTrial(tester, '提取候选设定');
  final initialConsent = find.text('同意此用途');
  await _until(
    tester,
    () => initialConsent.hitTestable().evaluate().length == 1,
    failure: () => _trialDialogState(tester),
  );
  expect(find.text('记忆与一致性复核').hitTestable(), findsWidgets);
  expect(find.text('准备模型请求').hitTestable(), findsNothing);
  await _tapActiveTrial(tester, '同意此用途');
  await _tapActiveTrial(tester, '准备模型请求');
  await _tapActiveTrial(tester, '预览请求');
  return _visibleConfiguredTrialJson(tester);
}

Future<void> _openStoryCandidateReview(WidgetTester tester) async {
  await _tapActiveTrial(tester, '核对候选设定');
  await _until(
    tester,
    () => find.text('保存所选设定（0）').hitTestable().evaluate().length == 1,
  );
  final button = find.widgetWithText(FilledButton, '保存所选设定（0）').hitTestable();
  expect(tester.widget<FilledButton>(button).onPressed, isNull);
}

Future<void> _saveOneCandidate(WidgetTester tester) async {
  final edit = find.byTooltip('编辑候选设定').last;
  await tester.ensureVisible(edit);
  await _tap(tester, edit);
  await _changeTxtField(tester, '知情人（可选）', '乙听闻');
  await _tapActiveTrial(tester, '保存');
  final candidate = find.byWidgetPredicate(
    (widget) =>
        widget is CheckboxListTile &&
        widget.subtitle is Text &&
        ((widget.subtitle as Text).data?.contains('知情人 乙听闻') ?? false),
  );
  await _until(tester, () => candidate.evaluate().length == 1);
  await tester.ensureVisible(candidate);
  await _tap(tester, candidate);
  await _tapActiveTrial(tester, '保存所选设定（1）');
  await _until(
    tester,
    () => find.text('本章衔接').hitTestable().evaluate().isEmpty,
  );
}

Future<void> _assertStoryCandidateSaved(
  BookChapterVariants variants,
  BookWorkBranch previous,
  CancellationToken token,
) async {
  final current = (await variants.workBranches(token)).single;
  expect(current.count, previous.count + 1);
  final notes = await variants.workStory(
    current.id,
    current.head!,
    token,
    firstChapterId: variants.chapter.id,
    lastChapterId: variants.chapter.id,
  );
  expect(notes.notes, hasLength(2));
  final fact = notes.notes.singleWhere(
    (note) => note.entry.perspective == '乙听闻',
  );
  expect(fact.entry.content, _acceptedStory);
  expect(fact.entry.checked, isFalse);
  expect(
    notes.notes
        .singleWhere((note) => note.entry.content == _lockedStory)
        .entry
        .locked,
    isTrue,
  );
  final edition = await variants.workEdition(current.id, current.head!, token);
  final text = await variants.readWorkChapter(
    edition.changed.singleWhere(
      (item) => item.chapter.id == variants.chapter.id,
    ),
    token,
  );
  expect(
    fact.entry.draftEvidence?.start,
    text.modified.lastIndexOf(_storyCandidateQuote),
  );
  expect(
    readStoryTextEvidence(fact.entry.draftEvidence!, text.modified),
    _storyCandidateQuote,
  );
}

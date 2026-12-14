part of 'phase_two_local_voice_test.dart';

const _modelFirst = '船很近🙂。';
const _modelNext = '星光很亮。';
const _modelSelection = '$_modelFirst$_modelNext';
const _modelBody = '来自港口。$_modelFirst远处灯火。$_modelSelection';
final _fixtureVoiceEndpoint = Uri.https('voice-model.example', '/speech/v1');
final _fixtureAzureEndpoint = Uri.https(
  'azure-voice.example',
  '/cognitiveservices/v1',
);
const _fixtureAzureVoice = 'zh-CN-XiaoxiaoNeural';

Future<void> _configuredNativeSpeech(
  WidgetTester tester, {
  ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
}) {
  final http = _nativeVoiceHttp(protocol, milliseconds: 2100);
  return http.run(
    () => _exerciseConfiguredNativeSpeech(tester, http, protocol),
  );
}

ModelHttpFixture _nativeVoiceHttp(
  ModelServiceProtocol protocol, {
  required int milliseconds,
}) {
  final azure = protocol == ModelServiceProtocol.azureSpeech;
  return ModelHttpFixture(
    azure
        ? _fixtureAzureEndpoint
        : Uri.parse('$_fixtureVoiceEndpoint/audio/speech'),
    (_) {
      final bytes = azure
          ? sampleSpeechWave(milliseconds: milliseconds, rate: 24000)
          : sampleSpeechPcm(milliseconds: milliseconds);
      return (
        status: HttpStatus.ok,
        headers: {
          HttpHeaders.contentTypeHeader: azure ? 'audio/wav' : 'audio/pcm',
        },
        body: Stream.fromIterable([
          Uint8List.sublistView(bytes, 0, 85),
          Uint8List.sublistView(bytes, 85),
        ]),
      );
    },
  );
}

Future<void> _exerciseConfiguredNativeSpeech(
  WidgetTester tester,
  ModelHttpFixture http,
  ModelServiceProtocol protocol,
) async {
  final root = await Directory.systemTemp.createTemp(
    'configured-voice-native-',
  );
  final calls = http.sent;
  final services = await AppServices.create(dataDirectory: root);
  final previous = PerformanceCounters.enabled;
  try {
    final (book, chapter) = await _configureNativeVoice(
      services,
      protocol: protocol,
    );
    await _mountReader(tester, services, book, chapter);
    final speech = services.readerSpeech;
    PerformanceCounters.enabled = true;
    final before = PerformanceCounters.snapshot()['network.started'] ?? 0;
    final range = await _openNativeSpeechRequest(tester);
    expect(http.opened, isEmpty);
    expect(calls, isEmpty);
    expect(find.text('确认后向上方 HTTPS 地址发送本轮核对的语音请求。'), findsOneWidget);
    expect(find.text('2 段 · 已缓存 0 段'), findsOneWidget);
    expect(
      tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((item) => item.data),
      contains(http.endpoint.toString()),
    );
    await _tapSpeechText(tester, '确认并朗读');
    await _playing(tester, speech);
    await tester.pump();
    expect(
      speech.range,
      TextRange(start: range.start, end: range.start + _modelFirst.length),
    );
    expect(
      tester.widget<ReaderViewport>(find.byType(ReaderViewport)).highlight,
      speech.range,
    );
    await _tapSpeech(tester, '跟随朗读');
    await tester.pump();
    expect(speech.follow, isFalse);
    expect(speech.highlight, isTrue);
    await _tapSpeech(tester, '句级高亮');
    await tester.pump();
    expect(speech.highlight, isFalse);
    expect(speech.follow, isFalse);
    await _tapSpeech(tester, '句级高亮');
    await tester.pump();
    await _tapSpeech(tester, '暂停朗读');
    await _until(tester, () => speech.status == ReaderSpeechStatus.paused);
    await _tapSpeech(tester, '继续朗读');
    await _playing(tester, speech);
    expect(calls, hasLength(1));
    await _until(
      tester,
      () => speech.hasPrevious && speech.status == ReaderSpeechStatus.playing,
    );
    expect(
      speech.range,
      TextRange(start: range.start + _modelFirst.length, end: range.end),
    );
    _expectNativeVoiceRequests(calls, protocol, [_modelFirst, _modelNext]);
    expect(http.opened, [http.endpoint, http.endpoint]);
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    await _openNativeSpeechRequest(tester);
    expect(find.text('2 段 · 已缓存 2 段'), findsOneWidget);
    await _tapSpeechText(tester, '播放缓存');
    await _playing(tester, speech);
    expect(calls, hasLength(2));
    final consent = services.externalSharingPolicy.consents.single;
    expect(consent.purpose, ExternalSharingPurpose.speech);
    await services.externalSharingPolicy.setConsent(consent, false);
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    await tester.pump();
    expect(speech.range, isNull);
    expect(
      tester.widget<ReaderViewport>(find.byType(ReaderViewport)).highlight,
      isNull,
    );
    expect(calls, hasLength(2));
    expect(PerformanceCounters.snapshot()['network.started'] ?? 0, before + 2);
  } finally {
    PerformanceCounters.enabled = previous;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

String _nativeSpeechText(ModelFixtureCall call, ModelServiceProtocol protocol) {
  final body = utf8.decode(call.bytes);
  if (protocol == ModelServiceProtocol.azureSpeech) {
    return XmlDocument.parse(body).rootElement.innerText;
  }
  return (jsonDecode(body) as Map)['input'] as String;
}

void _expectNativeVoiceRequests(
  List<ModelFixtureCall> calls,
  ModelServiceProtocol protocol,
  List<String> sentences,
) {
  expect(calls.map((item) => _nativeSpeechText(item, protocol)), sentences);
  for (final call in calls) {
    if (protocol == ModelServiceProtocol.azureSpeech) {
      expect(
        call.headers['ocp-apim-subscription-key'],
        'synthetic-native-voice-key',
      );
      expect(
        call.headers['x-microsoft-outputformat'],
        'riff-24khz-16bit-mono-pcm',
      );
      expect(
        call.headers[HttpHeaders.contentTypeHeader],
        'application/ssml+xml',
      );
      expect(call.headers[HttpHeaders.authorizationHeader], isNull);
      final ssml = XmlDocument.parse(utf8.decode(call.bytes));
      final voice = ssml.findAllElements('voice').single;
      expect(voice.getAttribute('name'), _fixtureAzureVoice);
    } else {
      expect(
        call.headers[HttpHeaders.authorizationHeader],
        'Bearer synthetic-native-voice-key',
      );
    }
  }
}

Future<(Book, BookChapter)> _configureNativeVoice(
  AppServices services, {
  String body = _modelBody,
  ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
}) async {
  final location = await _seedNativeVoiceBook(services, body: body);
  await _setNativeVoiceModel(services, protocol: protocol);
  return location;
}

Future<void> _setNativeVoiceModel(
  AppServices services, {
  ModelServiceProtocol protocol = ModelServiceProtocol.openAiCompatible,
  Uri? endpoint,
}) async {
  final store = services.modelServices;
  final azure = protocol == ModelServiceProtocol.azureSpeech;
  await store.save(
    label: '原生语音夹具',
    protocol: protocol,
    endpoint:
        endpoint ?? (azure ? _fixtureAzureEndpoint : _fixtureVoiceEndpoint),
    model: azure ? _fixtureAzureVoice : 'fixture-pcm-voice',
    secret: 'synthetic-native-voice-key',
  );
  final bindings = ModelSceneBindings(store);
  await bindings.assign(
    scene: ModelScene.speech,
    previous: await bindings.load(() {}),
    mode: ModelBindingMode.service,
    service: (await store.list()).single,
    check: () {},
  );
}

Future<(Book, BookChapter)> _seedNativeVoiceBook(
  AppServices services, {
  required String body,
}) async {
  final (book, chapters) = await _seedNativeVoiceChapters(services, [body]);
  return (book, chapters.single);
}

Future<(Book, List<BookChapter>)> _seedNativeVoiceChapters(
  AppServices services,
  List<String> bodies,
) async {
  final source = bookFixtureSource('configured-voice.example');
  final book = Book(
    source.id,
    BookKind.text,
    '配置语音样书',
    '',
    source.endpoint.resolve('/book'),
  );
  final chapter = BookChapter('序章', source.endpoint.resolve('/chapter'));
  final chapters = [
    chapter,
    for (var index = 1; index < bodies.length; index++)
      BookChapter(
        '第 ${index + 1} 章',
        source.endpoint.resolve('/chapter-$index'),
      ),
  ];
  final books = services.books;
  await books.importSources([source]);
  await books.saveSource(source, {'enabled': true});
  await books.store.saveBook(book, chapters: chapters, favorite: true);
  await books.store.write(
    'books_reader_preferences',
    const ReaderPreferences(
      mode: ReaderTurnMode.scroll,
      justify: false,
      immersive: false,
    ).toJson(),
  );
  for (final (index, chapter) in chapters.indexed) {
    await _saveNativeVoiceText(services, book, chapter, bodies[index]);
  }
  return (book, chapters);
}

Future<void> _saveNativeVoiceText(
  AppServices services,
  Book book,
  BookChapter chapter,
  String body,
) async {
  final books = services.books;
  final evidence = await books.downloadGuard.capture(
    book,
    chapter,
    book,
    chapter,
  );
  final lease = books.downloadGuard.lease();
  await books.store.saveProvenText(
    book,
    chapter,
    body,
    evidence,
    () => books.downloadGuard.validate(evidence, expected: lease),
  );
}

Future<TextRange> _openNativeSpeechRequest(WidgetTester tester) async {
  await tester.pumpAndSettle();
  final range = await _selectNativeSpeech(tester);
  await _tapSpeechText(tester, '朗读选区');
  await _tapSpeechText(tester, 'AI 朗读选区');
  final consent = find.text('同意此用途').hitTestable();
  final prepare = find.text('准备模型请求').hitTestable();
  await _until(
    tester,
    () => consent.evaluate().isNotEmpty || prepare.evaluate().isNotEmpty,
  );
  if (consent.evaluate().isNotEmpty) await tester.tap(consent);
  await _tapSpeechText(tester, '准备模型请求');
  await _tapSpeechText(tester, '预览语音请求');
  await _until(
    tester,
    () => find.textContaining('本次最多新增').evaluate().isNotEmpty,
  );
  return range;
}

Future<TextRange> _selectNativeSpeech(WidgetTester tester) async {
  final rendered = find
      .textContaining(_modelBody, findRichText: true)
      .hitTestable();
  await _until(tester, () => rendered.evaluate().length == 1);
  final paragraph = tester.renderObject<RenderParagraph>(rendered);
  final text = paragraph.text.toPlainText();
  final start = text.lastIndexOf(_modelSelection);
  final end = start + _modelSelection.length;
  final boxes = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: start, extentOffset: end),
  );
  final first = boxes.first.toRect();
  final last = boxes.last.toRect();
  final from = paragraph.localToGlobal(
    Offset(first.left + .1, first.center.dy),
  );
  final to = paragraph.localToGlobal(Offset(last.right - .1, last.center.dy));
  final drag = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 20));
  final middle = Offset.lerp(from, to, .5)!;
  await drag.moveTo(middle);
  await tester.pump(const Duration(milliseconds: 20));
  await drag.moveTo(to);
  await tester.pump(const Duration(milliseconds: 20));
  await drag.up();
  await tester.pump();
  final native = tester.allRenderObjects
      .whereType<ReadingMarkBox>()
      .where((box) => identical(box.paragraph, paragraph))
      .map((box) => box.selected)
      .nonNulls
      .toSet()
      .single;
  expect(native.startOffset, start);
  expect(native.endOffset, end);
  final menu = await tester.startGesture(
    paragraph.localToGlobal(first.center),
    kind: PointerDeviceKind.mouse,
    buttons: kSecondaryMouseButton,
  );
  await menu.up();
  await tester.pump();
  if (Platform.isAndroid) {
    final speech = find.text('朗读选区').hitTestable();
    final localizations = MaterialLocalizations.of(
      tester.element(find.byType(ReaderViewport)),
    );
    final more = find
        .descendant(
          of: find.byType(TextSelectionToolbar),
          matching: find.byTooltip(localizations.moreButtonTooltip),
        )
        .hitTestable();
    await _until(
      tester,
      () => speech.evaluate().isNotEmpty || more.evaluate().isNotEmpty,
    );
    if (speech.evaluate().isEmpty) {
      await tester.tap(more);
      await tester.pumpAndSettle();
    }
  }
  final view = tester.widget<ReaderViewport>(find.byType(ReaderViewport));
  final offset = view.text.lastIndexOf(_modelSelection);
  return TextRange(start: offset, end: offset + _modelSelection.length);
}

Future<void> _tapSpeechText(WidgetTester tester, String label) async {
  final action = find.text(label).hitTestable();
  await _until(tester, () => action.evaluate().length == 1);
  await tester.tap(action);
  await tester.pump();
}

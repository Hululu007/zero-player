part of 'phase_two_local_voice_test.dart';

Future<void> verifyNativeVoiceRecovery(
  WidgetTester tester, {
  required bool azure,
}) async {
  final run = _NativeVoiceRecovery(tester, azure);
  final root = await (await getTemporaryDirectory()).createTemp('speech-tls-');
  final previous = PerformanceCounters.enabled;
  PerformanceCounters.enabled = true;
  final traces = <Map<String, Object?>>[];
  try {
    await traceRequests(traces, () => run.verify(root));
    expect(traces, isEmpty);
    debugPrintSynchronously(
      'ZP_SPEECH_TLS_RECOVERY format=${azure ? "wav" : "pcm"} '
      'requests=2+1+0 partialDiscarded=true replayHighlights=2',
    );
  } finally {
    PerformanceCounters.enabled = previous;
    await root.delete(recursive: true);
  }
}

final class _NativeVoiceRecovery {
  _NativeVoiceRecovery(this.tester, this.azure);

  static const _firstMs = 1650;
  static const _nextMs = 700;
  final WidgetTester tester;
  final bool azure;
  late final protocol = azure
      ? ModelServiceProtocol.azureSpeech
      : ModelServiceProtocol.openAiCompatible;
  late final service = Uri.https(
    'models.example',
    azure ? '/cognitiveservices/v1' : '/v1',
  );
  late final endpoint = azure ? service : Uri.parse('$service/audio/speech');
  late final (Book, BookChapter) location;
  final sentences = <String>[];
  bool partial = false;
  bool disconnected = false;

  Future<void> verify(Directory root) async {
    final tls = await ModelTlsFixture.bind(endpoint, handle);
    final network = ModelUploadFixture(tls);
    try {
      // Allow new synthesis only against the isolated loopback provider.
      await _runModelReaderVoice(tester, (_) async {
        await HttpOverrides.runWithHttpOverrides(() async {
          await openLibrary(root, 0);
          expect(sentences, [_modelFirst, _modelNext]);
          await openLibrary(root, 1);
          expect(sentences, [_modelFirst, _modelNext, _modelNext]);
          expect(tls.listenerErrors, isEmpty);
        }, network);
      });
    } finally {
      await tls.close();
    }
    // No listener, no network-cost override and a fresh service instance.
    final attempts = tls.attempts.length;
    await HttpOverrides.runWithHttpOverrides(
      () => openLibrary(root, 2),
      network,
    );
    expect(tls.attempts, hasLength(attempts));
    expect(sentences, hasLength(3));
  }

  Future<void> handle(HttpRequest request) async {
    expectSync(request.method, 'POST');
    expectSync(request.requestedUri, endpoint);
    final body = await utf8.decoder.bind(request).join();
    final auth = azure
        ? 'ocp-apim-subscription-key'
        : HttpHeaders.authorizationHeader;
    expectSync(
      request.headers.value(auth),
      '${azure ? "" : "Bearer "}synthetic-native-voice-key',
    );
    final sentence = azure
        ? XmlDocument.parse(body).rootElement.innerText
        : (jsonDecode(body) as Map)['input'] as String;
    sentences.add(sentence);
    final milliseconds = sentence == _modelFirst ? _firstMs : _nextMs;
    final bytes = azure
        ? sampleSpeechWave(milliseconds: milliseconds, rate: 24000)
        : sampleSpeechPcm(milliseconds: milliseconds);
    final type = azure ? 'audio/wav' : 'audio/pcm';
    if (sentences.length == 2) {
      final peer = await request.response.detachSocket(writeHeaders: false);
      try {
        peer.write(
          'HTTP/1.1 200 OK\r\nContent-Type: $type\r\n'
          'Content-Length: ${bytes.length}\r\n\r\n',
        );
        peer.add(bytes.sublist(0, 4096));
        await peer.flush();
        partial = true;
        await peer.drain<void>();
      } on IOException {
        if (!partial) rethrow;
      } finally {
        peer.destroy();
        disconnected = true;
      }
      return;
    }
    request.response.headers.contentType = ContentType.parse(type);
    request.response.contentLength = bytes.length;
    request.response.add(bytes);
    await request.response.close();
  }

  Future<void> openLibrary(Directory root, int cached) async {
    final services = await AppServices.create(dataDirectory: root);
    final speech = services.readerSpeech;
    final playing = Stopwatch();
    final elapsed = <int>[];
    void measure() {
      if (speech.status == ReaderSpeechStatus.playing) {
        playing.start();
      } else if (playing.isRunning) {
        playing.stop();
        elapsed.add(playing.elapsedMilliseconds);
        playing.reset();
      }
    }

    speech.addListener(measure);
    try {
      if (cached == 0) {
        location = await _seedNativeVoiceBook(services, body: _modelBody);
        await _setNativeVoiceModel(
          services,
          protocol: protocol,
          endpoint: service,
        );
      }
      final (book, chapter) = location;
      await _mountReader(tester, services, book, chapter);
      final before = PerformanceCounters.snapshot()['network.started'] ?? 0;
      final range = await _openNativeSpeechRequest(tester);
      expect(find.text('2 段 · 已缓存 $cached 段'), findsOneWidget);
      expect(find.textContaining('本次最多新增 ${2 - cached} 次'), findsOneWidget);
      expect(find.textContaining('音频无句时标'), findsOneWidget);
      expect(PerformanceCounters.snapshot()['network.started'] ?? 0, before);
      await _tapSpeechText(tester, cached == 2 ? '播放缓存' : '确认并朗读');
      await _playing(tester, speech);
      await _expectReaderModelHighlight(tester, speech, _modelFirst);
      expect(speech.range!.start, range.start);
      if (cached == 0) {
        await _until(tester, () => partial);
        expect(disconnected, isFalse);
        final policy = services.externalSharingPolicy;
        final grant = policy.consents.single;
        expect(grant.purpose, ExternalSharingPurpose.speech);
        await policy.setConsent(grant, false);
        await _until(
          tester,
          () => disconnected && speech.status == ReaderSpeechStatus.idle,
        );
        expect(speech.range, isNull);
        expect(_modelReaderViewport(tester)?.highlight, isNull);
      } else {
        await _until(
          tester,
          () =>
              speech.status == ReaderSpeechStatus.playing && speech.hasPrevious,
        );
        await _expectReaderModelHighlight(tester, speech, _modelNext);
        expect(speech.range!.end, range.end);
        await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
      }
      final delta =
          (PerformanceCounters.snapshot()['network.started'] ?? 0) - before;
      expect(delta, 2 - cached);
      debugPrintSynchronously(
        'ZP_SPEECH_TLS_SESSION cached=$cached requests=$delta playingMs=$elapsed',
      );
      // A native EOF while the audio output still has queued samples must
      // not advance the reader hundreds of milliseconds before the clip ends.
      expect(elapsed, [
        greaterThanOrEqualTo(_firstMs - 120),
        if (cached != 0) greaterThanOrEqualTo(_nextMs - 120),
      ]);
    } finally {
      speech.removeListener(measure);
      await tester.pumpWidget(const SizedBox.shrink());
      await services.close();
    }
  }
}

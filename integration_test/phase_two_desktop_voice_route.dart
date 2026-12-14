part of 'phase_two_local_voice_test.dart';

Future<void> _desktopSpeechKeepsVoice(WidgetTester tester) async {
  final root = await Directory.systemTemp.createTemp('reader-sapi-tray-');
  final services = await AppServices.create(dataDirectory: root);
  final originalTitle = await windowManager.getTitle();
  final title = 'Zero Player tray speech integration $pid';
  final tray = services.platform.radioTray!;
  try {
    await windowManager.setTitle(title);
    final (book, _) = await _seedNativeVoiceBook(services, body: _awayOriginal);
    await _mountVoiceShelf(tester, services);
    await _openVoiceBook(tester, book);
    await _startNarration(tester);
    final speech = services.readerSpeech;
    await _playing(tester, speech);
    await _tapSpeech(tester, '离页继续朗读');
    await _until(
      tester,
      () =>
          _miniStop.evaluate().isNotEmpty &&
          find.byType(BookReaderPage).evaluate().isEmpty,
    );
    expect(speech.hasPrevious, isFalse);
    await _expectSpeechTray(tester, registered: true);
    await windowManager.close();
    await _waitVoiceWindow(
      () async => !await windowManager.isVisible(),
      'The native window did not hide to its tray',
    );
    expect(speech.playing, isTrue);
    await _waitVoiceWindow(
      () async => speech.playing && speech.hasPrevious,
      'SAPI did not reach the next sentence with the window hidden',
    );
    expect(await windowManager.isVisible(), isFalse);
    _deliverSpeechTestLock(title);
    await _waitVoiceWindow(
      () async => speech.status == ReaderSpeechStatus.idle && !speech.active,
      'The hidden session did not close after the window message',
    );
    expect(speech.interruption, ReaderSpeechInterruption.desktopSession);
    expect(speech.range, isNull);
    expect(await windowManager.isVisible(), isFalse);
    await tray.show();
    await _expectSpeechTray(tester, registered: false);
    await _until(tester, () => _miniStop.evaluate().isEmpty);
  } finally {
    await tray.show();
    await windowManager.setTitle(originalTitle);
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _waitVoiceWindow(
  Future<bool> Function() done,
  String failure,
) async {
  final elapsed = Stopwatch()..start();
  while (!await done()) {
    if (elapsed.elapsed > const Duration(seconds: 15)) fail(failure);
    await Future<void>.delayed(const Duration(milliseconds: 40));
  }
}

void _deliverSpeechTestLock(String title) {
  final user32 = DynamicLibrary.open('user32.dll');
  final findWindow = user32
      .lookupFunction<
        Pointer<Void> Function(Pointer<Utf16>, Pointer<Utf16>),
        Pointer<Void> Function(Pointer<Utf16>, Pointer<Utf16>)
      >('FindWindowW');
  final foregroundOwner = user32
      .lookupFunction<
        Uint32 Function(Pointer<Void>, Pointer<Uint32>),
        int Function(Pointer<Void>, Pointer<Uint32>)
      >('GetWindowThreadProcessId');
  final post = user32
      .lookupFunction<
        Int32 Function(Pointer<Void>, Uint32, IntPtr, IntPtr),
        int Function(Pointer<Void>, int, int, int)
      >('PostMessageW');
  final name = title.toNativeUtf16();
  final owner = calloc<Uint32>();
  try {
    final window = findWindow(nullptr, name);
    expect(window, isNot(nullptr));
    expect(foregroundOwner(window, owner), isNonZero);
    expect(owner.value, pid);
    const sessionChange = 0x02b1; // WM_WTSSESSION_CHANGE
    const sessionLock = 0x7; // WTS_SESSION_LOCK
    expect(post(window, sessionChange, sessionLock, 0), isNonZero);
  } finally {
    calloc.free(owner);
    malloc.free(name);
  }
}

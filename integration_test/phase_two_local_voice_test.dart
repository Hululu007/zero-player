import 'dart:io';
import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';
import 'package:xml/xml.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/app/product_app.dart';
import 'package:zero_player/core/diagnostics/performance_counters.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/network/request_trace.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/core/platform/offline_speech_inventory.dart';
import 'package:zero_player/features/books/application/book_adopted_translations.dart';
import 'package:zero_player/features/books/application/book_chapter_variants.dart';
import 'package:zero_player/features/books/application/book_model_authorization.dart';
import 'package:zero_player/features/books/application/book_reading_assistant.dart';
import 'package:zero_player/features/books/application/book_reading_snapshot.dart';
import 'package:zero_player/features/books/application/reader_offline_speech.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_text_version.dart'
    show versionTextDigest;
import 'package:zero_player/features/books/presentation/book_detail_page.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_speech_mini_player.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/books/presentation/reading_mark_span.dart';
import 'package:zero_player/features/settings/data/model_scene_bindings.dart';
import 'package:zero_player/features/settings/data/model_service_store.dart';
import 'package:zero_player/features/supervision/application/external_sharing_policy.dart';

import '../test_support/book_fixture_source.dart';
import '../test_support/local_voice_fixture.dart';
import '../test_support/model_http_fixture.dart';
import '../test_support/model_tls_fixture.dart';
import '../test_support/model_upload_fixture.dart';

part 'phase_two_configured_voice_route.dart';
part 'phase_two_voice_recovery_route.dart';
part 'phase_two_bilingual_voice_route.dart';
part 'phase_two_speech_chapter_route.dart';
part 'phase_two_adopted_voice_chapter_route.dart';
part 'phase_two_background_voice_route.dart';
part 'phase_two_desktop_voice_route.dart';
part 'phase_two_android_voice_route.dart';
part 'phase_two_android_voice_availability.dart';
part 'phase_two_cached_voice_route.dart';
part 'phase_two_android_adopted_voice_route.dart';
part 'phase_two_model_reader_voice_route.dart';

const _first = '原文一。';
const _second = '原文二🙂。';
const _body = '$_first$_second';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (const bool.fromEnvironment('ZERO_PLAYER_MODEL_READER_VOICE_ONLY')) {
    _registerModelReaderVoiceTests();
    return;
  }
  if (_registerAndroidVoiceTests()) return;
  if (Platform.isWindows) _registerModelReaderVoiceTests();
  testWidgets(
    'the reader replays cached audio through the native player offline',
    _readOffline,
    skip: !Platform.isAndroid && !Platform.isWindows,
  );
  testWidgets(
    'the native reader sends checked Speech requests through the HTTP fixture and replays the cache',
    _configuredNativeSpeech,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'the native reader sends checked Azure SSML through the HTTP fixture and replays WAV',
    (tester) => _configuredNativeSpeech(
      tester,
      protocol: ModelServiceProtocol.azureSpeech,
    ),
    skip: !Platform.isWindows,
  );
  testWidgets(
    'Azure WAV starts at the selected bilingual paragraph and shares its cache across orders',
    _configuredBilingualSpeech,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'installed SAPI reads the chosen private paragraph and stops on vault lock',
    _selectedSystemSpeech,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'installed SAPI hands off chapters, preserves pause and refuses blocked text',
    _systemChapterHandoff,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'local playback reuses each chapter cache across speech navigation',
    _cachedChapterHandoff,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'bilingual speech turns through the adopted chapter in the same language and refuses a stale translation',
    _systemAdoptedChapterTurn,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'bilingual chapter turn requires fresh confirmation before the next model voice request',
    _configuredAdoptedChapterTurn,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'the bookshelf mini player controls opted-in SAPI speech and hands off to other playback',
    _systemSpeechLeavesReader,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'private adopted speech leaves the bilingual page with a redacted title and stops on lock',
    _privateSpeechLeavesReader,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'local clips keep playing after leaving and are revoked when the saved text changes',
    _localSpeechLeavesReader,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'Windows tray playback advances while hidden and stops on a session-lock message',
    _desktopSpeechKeepsVoice,
    skip: !Platform.isWindows,
  );
  testWidgets(
    'adopted translation cache leaves the bilingual page and stops on source revision',
    _cachedAdoptedSpeechLeavesReader,
    skip: !Platform.isWindows,
  );
}

bool _registerAndroidVoiceTests() {
  if (const bool.fromEnvironment('ZERO_PLAYER_ANDROID_VOICE_AVAILABILITY')) {
    testWidgets(
      'Android reader reports missing local voice capability before and after the engine is disabled',
      _androidSpeechAvailability,
      skip: !Platform.isAndroid,
      timeout: const Timeout(Duration(minutes: 4)),
    );
    return true;
  }
  if (const bool.fromEnvironment('ZERO_PLAYER_ANDROID_ADOPTED_CACHE_TEST')) {
    testWidgets(
      'Android replays adopted translation cache away and revokes a changed translation',
      _androidAdoptedCache,
      skip: !Platform.isAndroid,
      timeout: const Timeout(Duration(minutes: 5)),
    );
    return true;
  }
  const background = bool.fromEnvironment(
    'ZERO_PLAYER_ANDROID_SPEECH_BACKGROUND_TEST',
  );
  if (background) {
    testWidgets(
      'Android Home, screen-off and media controls govern detached system speech',
      _androidSpeechBackground,
      skip: !Platform.isAndroid,
      timeout: const Timeout(Duration(minutes: 4)),
    );
    testWidgets(
      'Android private adopted speech leaves its page and stops when the vault locks',
      _privateSpeechLeavesReader,
      skip: !Platform.isAndroid,
    );
  }
  if (background ||
      const bool.fromEnvironment('ZERO_PLAYER_ANDROID_CACHED_SPEECH_TEST')) {
    testWidgets(
      'Android plays verified model cache at Home and stops on miss, focus loss or revocation',
      _cachedSpeechLeavesReader,
      skip: !Platform.isAndroid,
      timeout: const Timeout(Duration(minutes: 4)),
    );
    return true;
  }
  return false;
}

Future<void> _readOffline(WidgetTester tester) async {
  final root = await (await getTemporaryDirectory()).createTemp(
    'voice-reader-',
  );
  final source = bookFixtureSource('voice-fixture.example');
  final book = Book(
    source.id,
    BookKind.text,
    '朗读样书',
    '',
    source.endpoint.resolve('/book'),
  );
  final chapter = BookChapter('序章', source.endpoint.resolve('/chapter'));
  final provider = FakeBookSpeechProvider(
    render: (_, _) async => sampleSpeechWave(milliseconds: 1400),
  );
  final services = await _library(root, provider);
  try {
    final books = services.books;
    await books.importSources([source]);
    await books.saveSource(source, {'enabled': true});
    await books.store.saveBook(book, chapters: [chapter], favorite: true);
    await books.store.write(
      'books_reader_preferences',
      const ReaderPreferences(
        mode: ReaderTurnMode.scroll,
        justify: false,
        immersive: false,
      ).toJson(),
    );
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
      _body,
      evidence,
      () => books.downloadGuard.validate(evidence, expected: lease),
    );
    await _openReader(tester, services, book, chapter);
    final speech = services.readerSpeech;
    await _playing(tester, speech);
    final start = chapter.title.length + 2;
    expect(speech.range, TextRange(start: start, end: start + _first.length));
    expect(provider.calls, [_first]);
    await _tapSpeech(tester, '跟随朗读');
    await tester.pump();
    expect(speech.follow, isFalse);
    expect(speech.highlight, isTrue);
    await _tapSpeech(tester, '暂停朗读');
    await _until(tester, () => speech.status == ReaderSpeechStatus.paused);
    await _tapSpeech(tester, '继续朗读');
    await _playing(tester, speech);
    expect(provider.calls, [_first]);
    await _until(
      tester,
      () => speech.hasPrevious && speech.status == ReaderSpeechStatus.playing,
    );
    expect(
      speech.range,
      TextRange(start: start + _first.length, end: start + _body.length),
    );
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    expect(provider.calls, [_first, _second]);
    await _selectBody(tester);
    await _playing(tester, speech);
    expect(speech.range, TextRange(start: start, end: start + _first.length));
    await _until(tester, () => speech.status == ReaderSpeechStatus.idle);
    await _suspendReaderSpeech(tester, services, speech);
    expect(provider.calls, [_first, _second]);
  } catch (_) {
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
    rethrow;
  }
  await tester.pumpWidget(const SizedBox.shrink());
  await services.close();
  final reopened = await _library(root, provider);
  try {
    await _mountReader(tester, reopened, book, chapter);
    await _selectBody(tester);
    await _playing(tester, reopened.readerSpeech);
    await _until(
      tester,
      () => reopened.readerSpeech.status == ReaderSpeechStatus.idle,
    );
    expect(provider.calls, [_first, _second]);
    await _manageCache(tester);
  } finally {
    await tester.pumpWidget(const SizedBox.shrink());
    await reopened.close();
    await root.delete(recursive: true);
  }
}

Future<void> _suspendReaderSpeech(
  WidgetTester tester,
  AppServices services,
  ReaderOfflineSpeech speech,
) async {
  await _selectBody(tester);
  await _playing(tester, speech);
  await services.settings.update({'networkNovelsEnabled': false});
  await services.syncBookModules();
  await _until(
    tester,
    () =>
        speech.status == ReaderSpeechStatus.idle &&
        find.text('该阅读模块已停用').evaluate().isNotEmpty,
  );
  expect(find.byType(ReaderViewport), findsNothing);
  await services.settings.update({'networkNovelsEnabled': true});
  await services.syncBookModules();
}

Future<void> _manageCache(WidgetTester tester) async {
  await _tapSpeech(tester, '阅读菜单');
  await _tapSpeech(tester, '标注与笔记');
  await tester.pumpAndSettle();
  await tester.tap(find.text('本书朗读缓存'));
  final preserve = find
      .widgetWithText(SwitchListTile, '保留本书离线音频')
      .hitTestable();
  await _until(tester, () => preserve.evaluate().isNotEmpty);
  expect(find.textContaining('当前容量上限'), findsOneWidget);
  await tester.tap(preserve);
  await _until(tester, () => tester.widget<SwitchListTile>(preserve).value);
  final clear = find.widgetWithText(TextButton, '清除本书缓存').hitTestable();
  await _until(
    tester,
    () =>
        clear.evaluate().isNotEmpty &&
        tester.widget<TextButton>(clear).onPressed != null,
  );
  await tester.tap(clear);
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, '清除'));
  await _until(tester, () => find.text('本书占用 0 B').evaluate().isNotEmpty);
  expect(tester.widget<SwitchListTile>(preserve).value, isTrue);
  expect(tester.takeException(), isNull);
}

Future<AppServices> _library(
  Directory root,
  FakeBookSpeechProvider provider,
) async {
  final services = AppServices.scoped(
    root,
    AppDatabase(File('${root.path}/books.sqlite')),
    bookSpeechProvider: provider,
  );
  await services.settings.load();
  await services.supervision.load();
  return services;
}

Future<void> _openReader(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookChapter chapter,
) async {
  await _mountReader(tester, services, book, chapter);
  final menu = find.byTooltip('阅读菜单').hitTestable();
  await _until(tester, () => menu.evaluate().isNotEmpty);
  await tester.tap(menu);
  final speak = find.byTooltip('从当前位置朗读').hitTestable();
  await _until(tester, () => speak.evaluate().isNotEmpty);
  await tester.pumpAndSettle();
  await tester.tap(speak);
  await _chooseLocal(tester);
}

Future<void> _mountReader(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookChapter chapter, {
  List<BookChapter>? chapters,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: BookReaderPage(
        repository: services.books,
        book: book,
        chapters: chapters ?? [chapter],
        initial: chapter,
      ),
    ),
  );
  await _until(
    tester,
    () =>
        find.byType(ReaderViewport).evaluate().isNotEmpty &&
        (tester.binding.lifecycleState ?? AppLifecycleState.resumed) ==
            AppLifecycleState.resumed,
  );
}

Future<void> _selectBody(WidgetTester tester) async {
  await tester.pumpAndSettle();
  final reader = tester.widget<ReaderViewport>(find.byType(ReaderViewport));
  final start = reader.text.indexOf(_body);
  expect(start, isNonNegative);
  reader.onSpeakSelection!((start: start, end: start + _body.length));
  await _chooseLocal(tester);
}

Future<void> _chooseLocal(WidgetTester tester) async {
  final local = find.text('本机合成朗读');
  await _until(
    tester,
    () => local.evaluate().isNotEmpty,
    failure: () => tester.widgetList<SnackBar>(find.byType(SnackBar)).isEmpty
        ? null
        : tester
              .widgetList<SnackBar>(find.byType(SnackBar))
              .map((bar) => bar.content)
              .join(),
  );
  await tester.pumpAndSettle();
  await tester.tap(local);
}

Future<void> _tapSpeech(WidgetTester tester, String tooltip) async {
  final button = find.byTooltip(tooltip).hitTestable();
  await _until(tester, () => button.evaluate().isNotEmpty);
  await tester.tap(button);
}

Future<void> _playing(WidgetTester tester, ReaderOfflineSpeech speech) =>
    _until(
      tester,
      () => speech.status == ReaderSpeechStatus.playing,
      failure: () =>
          speech.status == ReaderSpeechStatus.failed ? speech.message : null,
    );

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  String? Function()? failure,
}) async {
  for (
    var attempt = 0;
    attempt < 280 && !ready() && failure?.call() == null;
    attempt++
  ) {
    await tester.pump(const Duration(milliseconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
  expect(
    ready(),
    isTrue,
    reason:
        failure?.call() ??
        'Lifecycle ${tester.binding.lifecycleState}; '
            'dialogs ${find.byType(SimpleDialog, skipOffstage: false).evaluate().length}',
  );
}

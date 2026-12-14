import 'dart:convert';
import 'dart:io';
import 'dart:ui' show DisplayFeatureType;

import 'package:flutter/foundation.dart' show debugPrintSynchronously;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/app/product_app.dart';
import 'package:zero_player/app/shell.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_detail_page.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/books_page.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';
import 'package:zero_player/features/books/presentation/reader_style.dart';
import 'package:zero_player/features/playback/presentation/playback_surface.dart';
import 'package:zero_player/media/engine/media_kit_engine.dart';

import '../test_support/book_fixture_source.dart';

part 'phase_two_android_display_cases.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  if (const bool.fromEnvironment('ZERO_PLAYER_ANDROID_DISPLAY_TEST')) {
    _registerDisplayTests();
    return;
  }
  const configured = bool.fromEnvironment(
    'ZERO_PLAYER_ANDROID_NAVIGATION_TEST',
  );

  testWidgets(
    'Android rotation preserves the reading anchor and system Back order',
    (tester) => _withApp(tester, _phoneNavigation),
    skip: !Platform.isAndroid || !configured,
    timeout: const Timeout(Duration(minutes: 3)),
  );
  testWidgets(
    'Android D-pad wakes wide playback and opens options without seeking',
    (tester) => _withApp(tester, _widePlayback),
    skip: !Platform.isAndroid || !configured,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

const _onlyNovels = {
  'cinemaEnabled': false,
  'liveEnabled': false,
  'radioEnabled': false,
  'musicEnabled': false,
  'networkComicsEnabled': false,
  'networkAudiobooksEnabled': false,
  'publicationsEnabled': false,
  'cloudResourcesEnabled': false,
  'localVideoEnabled': false,
  'mode': 'television',
  'startFullscreen': false,
};
const _novel = '港口方向测试';
const _video = 'remote.mp4';

Future<void> _withApp(
  WidgetTester tester,
  Future<void> Function(WidgetTester, AppServices) exercise,
) async {
  final root = await Directory.systemTemp.createTemp('native-navigation-');
  final services = await AppServices.create(dataDirectory: root);
  final binding = tester.binding;
  final previousPointerEvents = binding.shouldPropagateDevicePointerEvents;
  binding.shouldPropagateDevicePointerEvents = true;
  HardwareKeyboard.instance.addHandler(_recordAndroidKey);
  try {
    expect(services.platform.android, isTrue);
    expect(services.platform.television, isFalse);
    await exercise(tester, services);
    expect(tester.takeException(), isNull);
  } finally {
    HardwareKeyboard.instance.removeHandler(_recordAndroidKey);
    binding.shouldPropagateDevicePointerEvents = previousPointerEvents;
    await tester.pumpWidget(const SizedBox.shrink());
    await services.close();
    await root.delete(recursive: true);
  }
}

Future<void> _mount(WidgetTester tester, AppServices services) =>
    tester.pumpWidget(
      ProviderScope(
        overrides: [servicesProvider.overrideWithValue(services)],
        child: const ProductApp(),
      ),
    );

Future<(Book, BookChapter)> _seedBook(AppServices services) async {
  final source = bookFixtureSource('android-navigation.example');
  final book = Book(
    source.id,
    BookKind.text,
    _novel,
    '',
    source.endpoint.resolve('/book'),
  );
  final chapter = BookChapter('码头的灯', source.endpoint.resolve('/chapter'));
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
  final body = List.generate(
    75,
    (index) =>
        '第 ${index + 1} 段。港口的灯还亮着🙂。木船停在水面，灯影在轻风中摇动。'
        '船工把写着航线的纸收好，沿着石阶走向远处的灯塔。',
  ).join('\n\n');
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
  return (book, chapter);
}

Future<void> _phoneNavigation(WidgetTester tester, AppServices services) async {
  await services.settings.update(_onlyNovels);
  final (book, chapter) = await _seedBook(services);
  await _mount(tester, services);
  await _until(tester, () => _location(tester) == '/discover', 'first home');
  await _recordViewport(
    tester,
    services,
    'phone-portrait',
    Orientation.portrait,
  );
  _expectBottom(tester, ['发现', '阅读', '更多']);
  expect(services.settings.value.filterAdult, isTrue);
  expect(find.text('是否设置监管模式？'), findsOneWidget);
  await _tap(tester, find.byTooltip('关闭监管邀请'));
  await _until(
    tester,
    () => services.installationAccess.introductionSeen,
    'invitation',
  );
  expect(services.settings.value.filterAdult, isTrue);

  await _openBook(tester);
  await tester.pumpAndSettle();
  final viewport = find.byType(ReaderViewport);
  await _until(tester, () {
    final scroll = _readerScroll(tester);
    return scroll != null &&
        scroll.hasClients &&
        scroll.position.hasContentDimensions &&
        scroll.position.maxScrollExtent > 1000;
  }, 'reader has scrollable text');
  expect(tester.widget<ReaderViewport>(viewport).text, contains(chapter.title));
  _action('reader-scroll');
  await _until(tester, () {
    final scroll = _readerScroll(tester);
    return scroll != null && scroll.hasClients && scroll.position.pixels > 300;
  }, 'Android swipe advances the text');
  await tester.pumpAndSettle();
  final before = await _savedAnchor(tester, services, book, chapter);
  _record('reader-scroll', {
    'scrollPixels': _readerScroll(tester)!.position.pixels,
    'savedOffset': before,
  });
  expect(before, greaterThan(0));
  expect(_readerScroll(tester)!.position.pixels, greaterThan(300));

  await _rotateReader(tester, services, book, chapter, before);
  await _backFromReader(tester);
  await _turnOffLastModule(tester, services);
}

Future<void> _openBook(WidgetTester tester) async {
  await _tap(tester, find.widgetWithText(NavigationDestination, '阅读'));
  await _tap(tester, find.widgetWithText(ListTile, '网络小说'));
  await _tap(tester, find.text('书架'));
  await _tap(tester, find.text(_novel));
  final start = find.byWidgetPredicate(
    (widget) =>
        widget is Text && (widget.data == '开始阅读' || widget.data == '继续阅读'),
    description: 'start or resume reading',
  );
  final synopsis = find.byTooltip('回到作品简介').hitTestable();
  await _until(
    tester,
    () => start.evaluate().isNotEmpty || synopsis.evaluate().isNotEmpty,
    'book detail',
  );
  if (start.hitTestable().evaluate().isEmpty &&
      synopsis.evaluate().isNotEmpty) {
    await _tap(tester, synopsis);
  }
  await _until(
    tester,
    () => start.evaluate().length == 1,
    'book reading action',
  );
  await tester.ensureVisible(start);
  await _tap(tester, start);
}

Future<void> _rotateReader(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookChapter chapter,
  int before,
) async {
  for (final (stage, orientation) in [
    ('reader-landscape', Orientation.landscape),
    ('reader-portrait', Orientation.portrait),
  ]) {
    final previous = _readerScroll(tester);
    _action(stage);
    await _recordViewport(tester, services, stage, orientation);
    await _until(tester, () {
      final current = _readerScroll(tester);
      return current != null &&
          current != previous &&
          current.hasClients &&
          current.position.hasContentDimensions;
    }, '$stage reflow');
    expect(_readerScroll(tester)!.position.pixels, greaterThan(0));
    expect(await _savedAnchor(tester, services, book, chapter), before);
    _record(stage, {'bookOffset': before, 'chapter': chapter.title});
  }
}

Future<void> _backFromReader(WidgetTester tester) async {
  _action('back-reader');
  await _until(
    tester,
    () =>
        find.byType(BookReaderPage).evaluate().isEmpty &&
        find.byType(BookDetailPage).evaluate().isNotEmpty,
    'Back returns reader to detail',
  );
  _action('back-book');
  await _until(
    tester,
    () =>
        find.byType(BookDetailPage).evaluate().isEmpty &&
        find.byType(BooksPage).evaluate().isNotEmpty,
    'Back returns detail to shelf',
  );
  expect(find.text(_novel).hitTestable(), findsOneWidget);
  _action('back-shelf');
  await _until(
    tester,
    () => _location(tester) == '/discover',
    'Back to Discover',
  );
  expect(find.text('退出 Zero Player？'), findsNothing);
  _action('back-root');
  await _tap(tester, find.text('继续使用'));
  expect(_location(tester), '/discover');
  expect(find.text('退出 Zero Player？'), findsNothing);
}

Future<void> _turnOffLastModule(
  WidgetTester tester,
  AppServices services,
) async {
  await _tap(tester, find.widgetWithText(NavigationDestination, '更多'));
  await _tap(tester, find.widgetWithText(ListTile, '设置'));
  await _tap(tester, find.text('通用'));
  await _tap(tester, find.text('启动与模块'));
  final startupBar = find.widgetWithText(AppBar, '启动与模块');
  final startupScaffold = find.ancestor(
    of: startupBar,
    matching: find.byType(Scaffold),
  );
  final startupList = find.descendant(
    of: startupScaffold,
    matching: find.byType(Scrollable),
  );
  final novelSwitch = find.widgetWithText(SwitchListTile, '启用网络小说');
  await tester.scrollUntilVisible(novelSwitch, 170, scrollable: startupList);
  expect(tester.widget<SwitchListTile>(novelSwitch).value, isTrue);
  await _tap(tester, novelSwitch);
  await _until(
    tester,
    () => !services.settings.value.networkNovelsEnabled,
    'disable novels',
  );
  for (final toolbar in [startupBar, find.widgetWithText(AppBar, '通用')]) {
    await _tap(
      tester,
      find.descendant(of: toolbar, matching: find.byType(BackButton)),
    );
  }
  await _tap(tester, find.widgetWithText(NavigationDestination, '发现'));
  _expectBottom(tester, ['发现', '更多']);
  expect(find.text('管理模块'), findsOneWidget);
  _action('disabled-landscape');
  await _recordViewport(
    tester,
    services,
    'disabled-landscape',
    Orientation.landscape,
  );
  _expectBottom(tester, ['发现', '更多']);
  await _tap(tester, find.widgetWithText(NavigationDestination, '更多'));
  final drawer = find.byType(Drawer);
  expect(
    find.descendant(of: drawer, matching: find.text('设置')),
    findsOneWidget,
  );
  for (final label in ['影院', '直播', '广播', '音乐', '阅读', '本地', '网盘资源下载']) {
    expect(
      find.descendant(of: drawer, matching: find.text(label)),
      findsNothing,
    );
  }
}

Future<void> _widePlayback(WidgetTester tester, AppServices services) async {
  await services.settings.update({
    ..._onlyNovels,
    'networkNovelsEnabled': false,
    'localVideoEnabled': true,
  });
  final temporary = await getTemporaryDirectory();
  final request = await services.localVideo.open(
    '${temporary.path}/zero-player-p6/$_video',
  );
  try {
    final line = request.item.lines.single;
    await services.history.save(
      request.item,
      line,
      line.episodes.single,
      Duration.zero,
      const Duration(minutes: 1),
    );
  } finally {
    request.offline!.close();
  }
  await _mount(tester, services);
  await _until(tester, () => _location(tester) == '/discover', 'wide home');
  _action('wide-landscape');
  await _recordViewport(
    tester,
    services,
    'wide-landscape',
    Orientation.landscape,
    compact: false,
  );
  expect(find.byType(NavigationBar), findsNothing);
  await _tap(tester, find.byTooltip('展开导航 (Ctrl+M)'));
  await _tap(tester, find.widgetWithText(ListTile, '记录'));
  await _establishRemoteInput(tester);
  await _tap(tester, find.widgetWithText(ListTile, _video).hitTestable());
  final surface = find.byType(PlaybackSurface);
  await _until(tester, () => surface.evaluate().isNotEmpty, 'player');
  final controller = tester.widget<PlaybackSurface>(surface).controller;
  final engine = controller.engine as MediaKitEngine;
  final back = find.byTooltip('返回').hitTestable();
  await _until(
    tester,
    () =>
        (engine.player.state.width ?? 0) > 0 &&
        controller.originalPosition > const Duration(seconds: 1) &&
        back.evaluate().isEmpty,
    'video playing with auto-hidden controls',
  );
  final before = controller.originalPosition;
  final volume = controller.state.volume;
  _record('dpad-hidden', {'focus': _focusDescription()});
  _action('dpad-wake');
  await _until(tester, () => back.evaluate().isNotEmpty, 'D-pad wake');
  _record('dpad-wake', {'focus': _focusDescription()});
  final wakeFocus = FocusManager.instance.primaryFocus;
  _action('dpad-right');
  await _until(
    tester,
    () => FocusManager.instance.primaryFocus != wakeFocus,
    'D-pad moves the playback focus',
  );
  final optionsFocus = _focusDescription();
  _record('dpad-right', {'focus': optionsFocus});
  expect(optionsFocus['tooltip'], '选集与播放设置');
  _action('dpad-options');
  final sheet = find.byType(BottomSheet);
  await _until(
    tester,
    () => sheet.evaluate().isNotEmpty,
    'D-pad opens options',
  );
  await tester.pump(const Duration(milliseconds: 350));
  expect(
    find
        .descendant(of: sheet, matching: find.text('本地视频 · $_video'))
        .hitTestable(),
    findsOneWidget,
  );
  expect(controller.state.playing, isTrue);
  expect(controller.state.volume, volume);
  final moved = controller.originalPosition - before;
  expect(moved, greaterThanOrEqualTo(Duration.zero));
  expect(moved, lessThan(const Duration(seconds: 7)));
  expect(controller.error, isNull);
  _record('dpad-options', {
    'positionAdvanceMs': moved.inMilliseconds,
    'volume': volume,
    'decodedWidth': engine.player.state.width,
  });
  _action('back-options');
  await _until(tester, () => sheet.evaluate().isEmpty, 'Back closes options');
  expect(surface, findsOneWidget);
}

Future<void> _establishRemoteInput(WidgetTester tester) async {
  var received = false;
  bool observe(KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.arrowDown) {
      received = true;
    }
    return false;
  }

  HardwareKeyboard.instance.addHandler(observe);
  try {
    _action('wide-remote');
    await _until(tester, () => received, 'Android D-pad reaches the app');
  } finally {
    HardwareKeyboard.instance.removeHandler(observe);
  }
}

Future<int> _savedAnchor(
  WidgetTester tester,
  AppServices services,
  Book book,
  BookChapter chapter,
) async {
  await Future<void>.delayed(const Duration(milliseconds: 3400));
  await tester.pump();
  final saved =
      await services.books.store.read('books_shelf:${book.id}') as Map;
  expect(saved['last'], chapter.id);
  return saved['textOffset'] as int;
}

ScrollController? _readerScroll(WidgetTester tester) {
  final list = find.descendant(
    of: find.byType(ReaderViewport),
    matching: find.byType(ListView),
  );
  return list.evaluate().isEmpty
      ? null
      : tester.widget<ListView>(list).controller;
}

String? _location(WidgetTester tester) {
  final shell = find.byType(AppShell);
  return shell.evaluate().isEmpty
      ? null
      : GoRouter.of(tester.element(shell)).state.uri.path;
}

void _expectBottom(WidgetTester tester, List<String> labels) {
  final bar = tester.widget<NavigationBar>(
    find.byType(NavigationBar).hitTestable(),
  );
  expect(
    bar.destinations.cast<NavigationDestination>().map((item) => item.label),
    labels,
  );
}

Future<void> _recordViewport(
  WidgetTester tester,
  AppServices services,
  String stage,
  Orientation orientation, {
  bool compact = true,
}) async {
  final view = tester.view;
  await _until(tester, () {
    final size = view.physicalSize / view.devicePixelRatio;
    final actual = size.width > size.height
        ? Orientation.landscape
        : Orientation.portrait;
    return actual == orientation && (size.shortestSide < 600) == compact;
  }, stage);
  await tester.pump(const Duration(milliseconds: 320));
  final size = view.physicalSize / view.devicePixelRatio;
  final native = await services.platform.playbackDeviceSnapshot();
  expect(
    native['configurationOrientation'],
    orientation == Orientation.portrait ? 1 : 2,
  );
  _record(stage, {
    'width': size.width,
    'height': size.height,
    'orientation': orientation.name,
    'androidOrientation': native['configurationOrientation'],
    'televisionDevice': services.platform.television,
  });
}

void _action(String action) =>
    debugPrintSynchronously('ZP_ANDROID_NAV_ACTION $action');

bool _recordAndroidKey(KeyEvent event) {
  if (event is KeyDownEvent && !event.synthesized) {
    _record('system-key', {
      'logicalKey': event.logicalKey.keyLabel,
      'physicalKey': event.physicalKey.debugName,
      'focus': _focusDescription(),
    });
  }
  return false;
}

Map<String, Object?> _focusDescription() {
  final node = FocusManager.instance.primaryFocus;
  String? tooltip;
  node?.context?.visitAncestorElements((element) {
    tooltip = switch (element.widget) {
      Tooltip(:final message) => message,
      IconButton(:final tooltip) => tooltip,
      _ => null,
    };
    return tooltip == null;
  });
  return {'node': node?.toString(), 'tooltip': tooltip};
}

void _record(String stage, Map<String, Object?> data) =>
    debugPrintSynchronously(
      'ZP_ANDROID_NAV_RESULT ${jsonEncode({'stage': stage, ...data})}',
    );

Future<void> _tap(WidgetTester tester, Finder finder) async {
  final target = finder.hitTestable();
  await _until(tester, () => target.evaluate().length == 1, 'tap $finder');
  await tester.tap(target);
  await tester.pump(const Duration(milliseconds: 350));
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready,
  String description,
) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 15)) {
    await tester.pump(const Duration(milliseconds: 30));
    await Future<void>.delayed(const Duration(milliseconds: 30));
  }
  expect(ready(), isTrue, reason: description);
}

part of 'phase_two_android_navigation_test.dart';

void _registerDisplayTests() {
  testWidgets(
    'Android 200% text keeps phone navigation, the IME and cutout controls usable',
    (tester) => _withApp(tester, _systemDisplayMatrix),
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 4)),
  );
  testWidgets(
    'Android split screen keeps the shelf and settings reachable and restores the window',
    (tester) => _withApp(tester, _systemSplitScreen),
    skip: !Platform.isAndroid,
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

Finder _destination(String label) =>
    find.widgetWithText(NavigationDestination, label);

Future<void> _systemDisplayMatrix(
  WidgetTester tester,
  AppServices services,
) async {
  await services.settings.update({'startFullscreen': false});
  final (_, chapter) = await _seedBook(services);
  await _mount(tester, services);
  await _until(
    tester,
    () => _location(tester) == '/discover',
    'Discover opens',
  );
  await _tap(tester, find.byTooltip('关闭监管邀请'));
  await _checkPhoneWidth(tester, 320);
  await _checkSettingsBackGesture(tester);
  await _checkSystemKeyboard(tester);
  for (final width in [360, 412]) {
    _action('phone-$width');
    await _checkPhoneWidth(tester, width);
    await _openNovelModule(tester);
    await _tap(tester, find.text('书架'));
    await _until(
      tester,
      () => find.text(_novel).hitTestable().evaluate().length == 1,
      'shelf at ${width}dp',
    );
    await _tap(tester, _destination('发现'));
  }
  await _checkDisplayCutout(tester, chapter);
}

Future<void> _checkPhoneWidth(WidgetTester tester, int width) async {
  await _until(tester, () {
    final view = tester.view;
    return _logicalSize(tester).width.round() == width &&
        _logicalSize(tester).height.round() == 780 &&
        (view.platformDispatcher.textScaleFactor - 2).abs() < .01;
  }, 'Android ${width}dp at 200%');
  await tester.pump(const Duration(milliseconds: 350));
  _expectBottom(tester, ['发现', '影院', if (width >= 360) '音乐', '阅读', '更多']);
  for (final name in ['发现', '阅读', '更多']) {
    _expectInSafeArea(tester, _destination(name));
  }
  _record('phone-$width', _displayMetrics(tester));
  expect(tester.takeException(), isNull);
}

Future<void> _checkSettingsBackGesture(WidgetTester tester) async {
  await _openDrawerSettings(tester, checkMusic: true);
  await _tap(tester, find.text('通用'));
  await _tap(tester, find.text('启动与模块'));
  final startup = find.widgetWithText(AppBar, '启动与模块');
  expect(startup.hitTestable(), findsOneWidget);
  _action('back-gesture-startup');
  await _until(tester, () {
    return startup.evaluate().isEmpty &&
        find.widgetWithText(AppBar, '通用').evaluate().length == 1;
  }, 'back gesture closes the startup section');
  _action('back-gesture-general');
  await _until(tester, () {
    return find.widgetWithText(AppBar, '通用').evaluate().isEmpty &&
        _location(tester) == '/settings';
  }, 'back gesture keeps the Settings root');
  _action('back-gesture-settings');
  await _until(
    tester,
    () => _location(tester) == '/discover',
    'back gesture from Settings returns to Discover',
  );
  expect(find.text('继续使用'), findsNothing);
  _record('settings-back', {'route': _location(tester)});
}

Future<void> _checkSystemKeyboard(WidgetTester tester) async {
  await _openNovelModule(tester);
  await _tap(tester, find.text('搜书名、作者或书籍链接'));
  await _until(tester, () {
    return _logicalImeInset(tester) > 100 &&
        find.byType(NavigationBar).evaluate().isEmpty;
  }, 'the native IME replaces the bottom navigation');
  final field = find.byType(TextField).hitTestable();
  expect(field, findsOneWidget);
  expect(
    tester.getRect(field).bottom,
    lessThan(_logicalSize(tester).height - _logicalImeInset(tester) + 1),
  );
  _record('ime-open', _displayMetrics(tester));
  _action('back-gesture-ime');
  await _until(tester, () {
    return _logicalImeInset(tester) == 0 &&
        find.byType(NavigationBar).hitTestable().evaluate().length == 1;
  }, 'closing the native IME restores navigation');
  expect(_location(tester), '/reading');
  _expectInSafeArea(tester, _destination('发现'));
  _record('ime-closed', _displayMetrics(tester));
  await _tap(tester, _destination('发现'));
}

Future<void> _checkDisplayCutout(
  WidgetTester tester,
  BookChapter chapter,
) async {
  await _until(tester, () {
    return _hasCutout(tester) && _safePadding(tester).top > 0;
  }, 'Android portrait cutout reaches Flutter');
  await tester.pump(const Duration(milliseconds: 300));
  _checkHomeInsets(tester);
  _record('cutout-portrait', _displayMetrics(tester));

  _action('cutout-landscape');
  await _until(tester, () {
    final padding = _safePadding(tester);
    final size = _logicalSize(tester);
    return size.width > size.height &&
        _hasCutout(tester) &&
        padding.left + padding.right > 0;
  }, 'Android landscape cutout moves to a side');
  await tester.pump(const Duration(milliseconds: 300));
  _checkHomeInsets(tester);
  _record('cutout-landscape', _displayMetrics(tester));

  await _openBook(tester);
  final reader = find.byType(ReaderViewport);
  await _until(tester, () => reader.evaluate().length == 1, 'cutout reader');
  final text = tester.widget<ReaderViewport>(reader).text;
  expect(text, contains(chapter.title));
  _expectInSafeArea(tester, reader);
  _record('cutout-reader', _displayMetrics(tester));
  expect(tester.takeException(), isNull);
}

void _checkHomeInsets(WidgetTester tester) {
  _expectInSafeArea(tester, find.byTooltip('展开导航 (Ctrl+M)'));
  _expectInSafeArea(tester, _destination('发现'));
  _expectInSafeArea(tester, _destination('更多'));
}

Future<void> _systemSplitScreen(
  WidgetTester tester,
  AppServices services,
) async {
  await services.settings.update({'startFullscreen': false});
  await _seedBook(services);
  await _mount(tester, services);
  await _until(
    tester,
    () => _location(tester) == '/discover',
    'split test home',
  );
  _action('split-prepare');
  await _until(tester, () {
    final size = _logicalSize(tester);
    return size.width.round() == 412 && size.height.round() == 780;
  }, 'split screen baseline');
  await _tap(tester, find.byTooltip('关闭监管邀请'));
  await _openNovelModule(tester);
  await _tap(tester, find.text('书架'));
  final shelfBook = find.text(_novel).hitTestable();
  await _until(
    tester,
    () => shelfBook.evaluate().length == 1,
    'book before split',
  );

  _action('split-enter');
  await _until(tester, () {
    final size = _logicalSize(tester);
    return size.width.round() == 412 && size.height > 260 && size.height < 500;
  }, 'Android gives the app a bounded split window');
  await tester.pump(const Duration(milliseconds: 350));
  expect(_location(tester), '/reading');
  expect(shelfBook, findsOneWidget);
  _checkHomeInsets(tester);
  _record('split-enter', _displayMetrics(tester));
  await _checkSplitLandscape(tester, shelfBook);

  await _openDrawerSettings(tester, checkMusic: true);
  await _tap(tester, find.text('通用'));
  expect(find.widgetWithText(AppBar, '通用').hitTestable(), findsOneWidget);
  _action('split-exit');
  await _until(
    tester,
    () => _logicalSize(tester).height.round() == 780,
    'Android restores the full app window',
  );
  expect(find.widgetWithText(AppBar, '通用').hitTestable(), findsOneWidget);
  await _tap(tester, find.byType(BackButton));
  expect(_location(tester), '/settings');
  _checkHomeInsets(tester);
  _record('split-exit', _displayMetrics(tester));
  expect(tester.takeException(), isNull);
}

Future<void> _checkSplitLandscape(WidgetTester tester, Finder shelfBook) async {
  _action('split-landscape');
  await _until(tester, () {
    final size = _logicalSize(tester);
    final contentWidth = size.width - _safePadding(tester).horizontal;
    return size.height.round() == 412 &&
        size.width >= 360 &&
        contentWidth < 360;
  }, 'Android rotates the split window across the safe-width threshold');
  await tester.pump(const Duration(milliseconds: 350));
  final contentWidth =
      _logicalSize(tester).width - _safePadding(tester).horizontal;
  _expectBottom(tester, ['发现', '影院', '阅读', '更多']);
  expect(shelfBook, findsOneWidget);
  _checkHomeInsets(tester);
  _record('split-landscape', {
    ..._displayMetrics(tester),
    'contentWidth': contentWidth,
    'musicInBottomBar': _destination('音乐').evaluate().isNotEmpty,
  });
}

Future<void> _openNovelModule(WidgetTester tester) async {
  await _tap(tester, _destination('阅读'));
  await _tap(tester, find.widgetWithText(ListTile, '网络小说'));
  await _until(
    tester,
    () => _location(tester) == '/reading',
    'the reading menu opens network novels',
  );
}

Future<void> _openDrawerSettings(
  WidgetTester tester, {
  bool checkMusic = false,
}) async {
  await _tap(tester, _destination('更多'));
  final drawer = find.byType(Drawer);
  final list = find.descendant(of: drawer, matching: find.byType(Scrollable));
  if (checkMusic) {
    final music = find.descendant(
      of: drawer,
      matching: find.widgetWithText(ListTile, '音乐'),
    );
    await tester.scrollUntilVisible(music, 150, scrollable: list);
    expect(music.hitTestable(), findsOneWidget);
  }
  final settings = find.descendant(
    of: drawer,
    matching: find.widgetWithText(ListTile, '设置'),
  );
  await tester.scrollUntilVisible(settings, 170, scrollable: list);
  await _tap(tester, settings);
  await _until(
    tester,
    () => _location(tester) == '/settings',
    'Settings opens from the drawer',
  );
}

Size _logicalSize(WidgetTester tester) =>
    tester.view.physicalSize / tester.view.devicePixelRatio;

double _logicalImeInset(WidgetTester tester) =>
    tester.view.viewInsets.bottom / tester.view.devicePixelRatio;

EdgeInsets _safePadding(WidgetTester tester) => EdgeInsets.fromViewPadding(
  tester.view.viewPadding,
  tester.view.devicePixelRatio,
);

bool _hasCutout(WidgetTester tester) => tester.view.displayFeatures.any(
  (feature) => feature.type == DisplayFeatureType.cutout,
);

Map<String, Object?> _displayMetrics(WidgetTester tester) {
  final size = _logicalSize(tester);
  final padding = _safePadding(tester);
  return {
    'width': size.width,
    'height': size.height,
    'fontScale': tester.view.platformDispatcher.textScaleFactor,
    'imeBottom': _logicalImeInset(tester),
    'safeLeft': padding.left,
    'safeTop': padding.top,
    'safeRight': padding.right,
    'safeBottom': padding.bottom,
    'cutouts': [
      for (final feature in tester.view.displayFeatures)
        if (feature.type == DisplayFeatureType.cutout)
          [
            feature.bounds.left,
            feature.bounds.top,
            feature.bounds.right,
            feature.bounds.bottom,
          ],
    ],
  };
}

void _expectInSafeArea(WidgetTester tester, Finder control) {
  final target = control.hitTestable();
  expect(target, findsOneWidget);
  final rect = tester.getRect(target);
  final safe = _safePadding(
    tester,
  ).deflateRect(Offset.zero & _logicalSize(tester));
  expect(
    rect.left,
    greaterThanOrEqualTo(safe.left - 1),
    reason: '$control left',
  );
  expect(rect.top, greaterThanOrEqualTo(safe.top - 1), reason: '$control top');
  expect(
    rect.right,
    lessThanOrEqualTo(safe.right + 1),
    reason: '$control right',
  );
  expect(
    rect.bottom,
    lessThanOrEqualTo(safe.bottom + 1),
    reason: '$control bottom',
  );
}

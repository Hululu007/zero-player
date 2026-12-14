part of 'phase_two_local_excerpt_test.dart';

const _chapterText = '灯照着甲板。🙂\n\n船队穿过海湾。🙂\n\n岸上有人等候。';

Future<void> _checkConfiguredChapter(WidgetTester tester) async {
  const protocol = ModelServiceProtocol.gemini;
  final endpoint = Uri.https('native-model.example', '/chapter/v1beta');
  var receiving = false;
  var released = false;
  final lateReply = StreamController<List<int>>(
    onListen: () => receiving = true,
    onCancel: () => released = true,
  );
  late final ModelHttpFixture http;
  http = ModelHttpFixture(
    Uri.parse('$endpoint/models/local-fixture-model:generateContent'),
    (_) {
      final count = http.sent.length;
      if (count == 2) {
        return (
          status: HttpStatus.ok,
          headers: {HttpHeaders.contentTypeHeader: 'application/json'},
          body: lateReply.stream,
        );
      }
      return _nativeTextReply(protocol, '已译第 $count 段。');
    },
  );
  try {
    await http.run(
      () => _withOfflineReader(
        tester,
        _chapterText,
        (services) async {
          final store = services.books.store;
          final book = (await store.shelf()).single.book;
          final tasks = BookTranslationTasks(store);
          await _tap(tester, find.byTooltip('阅读菜单'));
          await _tap(tester, find.byTooltip('标注与笔记'));
          await _tap(tester, find.text('翻译本章'));
          await _confirmChapterModel(tester, first: true);
          await _tap(tester, find.text('核对模型请求'));
          await _until(
            tester,
            () => find.text('本章共 3 段 · 待发 3 次').evaluate().isNotEmpty,
          );
          expect(find.text(http.endpoint.toString()), findsOneWidget);
          expect(await tasks.list(book, () {}), isEmpty);
          expect(http.opened, isEmpty);
          await _tap(tester, find.text('取消核对'));
          expect(await tasks.list(book, () {}), isEmpty);

          await _tap(tester, find.text('核对模型请求'));
          await _tap(tester, find.text('确认并翻译'));
          await _until(tester, () => receiving);
          expect(http.sent, hasLength(2));
          await _tap(tester, find.text('暂停'));
          await _until(
            tester,
            () =>
                released &&
                find.text('已暂停，重新开始会读取已完成的段落').evaluate().isNotEmpty,
          );
          lateReply.add(utf8.encode(bookTextReplyFixture(protocol, '迟到的译文')));
          expect((await tasks.list(book, () {})).single.completed, isFalse);
          await _tap(tester, find.text('关闭'));

          await _resumeNativeChapter(tester, services);
          final submitted = http.sent
              .map((call) => utf8.decode(call.bytes))
              .toList();
          expect(submitted, hasLength(4));
          expect(submitted[2], submitted[1]);
          expect(submitted[0], contains('灯照着甲板。🙂'));
          expect(submitted[1], contains('船队穿过海湾。🙂'));
          expect(submitted[3], contains('岸上有人等候。'));
          expect((await tasks.list(book, () {})).single.completed, isTrue);
        },
        setup: (services) => _installNativeModel(
          services,
          endpoint,
          ModelScene.translation,
          protocol: protocol,
        ),
        modelRequests: 4,
      ),
    );
  } finally {
    unawaited(lateReply.close());
  }
}

Future<void> _confirmChapterModel(
  WidgetTester tester, {
  bool first = false,
}) async {
  if (first) {
    await _tap(tester, find.text('同意此用途'));
    expect(find.text('检查用途'), findsNothing);
  }
  await _tap(tester, find.text('准备模型请求'));
}

Future<void> _resumeNativeChapter(
  WidgetTester tester,
  AppServices services, {
  Future<void> Function()? beforeConfirm,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      key: const ValueKey('configured-chapter-tasks'),
      home: BookTranslationTasksPage(services: services),
    ),
  );
  await _tap(tester, find.text('摘录样书'));
  await _confirmChapterModel(tester);
  expect(
    tester.widget<TextField>(find.byType(TextField).last).readOnly,
    isTrue,
  );
  await _tap(tester, find.text('核对模型请求'));
  await _until(
    tester,
    () => find.text('本章共 3 段 · 待发 2 次').evaluate().isNotEmpty,
  );
  expect(find.text('上次请求结果未知，重试可能再次计费'), findsOneWidget);
  await beforeConfirm?.call();
  await _tap(tester, find.text('确认并翻译'));
  await _tap(tester, find.text('采用本章译文'));
  await _until(tester, () => find.text('已采用本章译文').evaluate().isNotEmpty);
  await _tap(tester, find.text('关闭'));
  if (find.byTooltip('标注与笔记').hitTestable().evaluate().isEmpty) {
    await _tap(tester, find.byTooltip('阅读菜单'));
  }
  await _tap(tester, find.byTooltip('标注与笔记'));
  await _tap(tester, find.text('已采用译文'));
  await _until(tester, () => find.text('已译第 1 段。').evaluate().isNotEmpty);
  expect(find.text('迟到的译文'), findsNothing);
}

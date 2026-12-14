part of 'phase_two_local_excerpt_test.dart';

Future<void> verifyReaderTlsRevocation(WidgetTester tester) async {
  final run = _ReaderTlsScenario(tester);
  final tls = await ModelTlsFixture.bind(run.endpoint, run.handle);
  try {
    final traces = <Map<String, Object?>>[];
    await HttpOverrides.runWithHttpOverrides(
      () => traceRequests(
        traces,
        () => _withOfflineReader(
          tester,
          _modelPassage,
          (services) => run.verify(services, tls),
          setup: run.setup,
          modelRequests: 4,
        ),
      ),
      ModelUploadFixture(tls, () => run.full.length - run.prefix.length),
    );
    expect(traces, isEmpty);
    debugPrintSynchronously(
      'ZP_READER_TLS_VERIFIED uploadAborted=true preResponseAborted=true '
      'writeRolledBack=true attempts=4 cached=true',
    );
  } finally {
    await tls.close();
  }
}

final class _ReaderTlsScenario {
  _ReaderTlsScenario(this.tester);

  final WidgetTester tester;
  final service = Uri.https('models.example', '/v1');
  late final endpoint = Uri.parse('$service/chat/completions');
  static const translation = 'The fleet came into view.';
  static const interrupted = 'Discard this unsaved reply.';
  late final String json;
  late final List<int> full;
  late final List<int> prefix;
  final received = <List<int>>[];
  final closed = <int>[];
  final waiting = <int>[];

  Future<void> setup(AppServices services) async {
    if (Platform.isAndroid) {
      await services.books.store.write(
        readerPreferencesKey,
        const ReaderPreferences(immersive: false).toJson(),
      );
    }
    await _installNativeModel(services, service, ModelScene.translation);
  }

  Future<void> handle(HttpRequest request) async {
    final index = received.length;
    final bytes = <int>[];
    received.add(bytes);
    expectSync(request.requestedUri, endpoint);
    expectSync(request.method, 'POST');
    expectSync(request.contentLength, full.length);
    expectSync(
      request.headers.value(HttpHeaders.authorizationHeader),
      'Bearer synthetic-native-test-key',
    );
    try {
      await for (final data in request) {
        bytes.addAll(data);
      }
    } on IOException {
      if (index != 0) rethrow;
      closed.add(index);
      return;
    }
    expectSync(bytes, full);
    if (index == 1) {
      final peer = await request.response.detachSocket(writeHeaders: false);
      waiting.add(index);
      try {
        await peer.drain<void>();
      } on IOException {
        // Some hosts reset the socket when the request is aborted.
      } finally {
        peer.destroy();
        closed.add(index);
      }
      return;
    }
    expectSync(index, inInclusiveRange(2, 3));
    request.response.headers.contentType = ContentType.json;
    final text = index == 2 ? interrupted : translation;
    request.response.add(utf8.encode(chatCompletionFixture(text)));
    await request.response.close();
  }

  Future<Finder> review(ExternalSharingPolicy policy, int i) async {
    await _openNativeModelMenu(tester);
    await _until(tester, () => find.text('同意此用途').evaluate().isNotEmpty);
    expect(policy.consents, isEmpty);
    await _tap(tester, find.text('同意此用途'));
    await _tap(tester, find.text('准备模型请求'));
    final input = find.byType(TextField).hitTestable();
    await _until(tester, () => input.evaluate().length == 1);
    await tester.enterText(input, '英语');
    await _tap(tester, find.text('预览请求'));
    final confirm = find.text(i == 0 ? '确认执行一次' : '确认重试一次');
    await _until(tester, () => confirm.evaluate().isNotEmpty);
    if (i > 0) {
      expect(find.text('上次结果未知，重试可能再次计费'), findsOneWidget);
    }
    expect(_selectableContent(endpoint.toString()), findsOneWidget);
    final details = find.text('查看完整请求内容');
    await tester.ensureVisible(details);
    await _tap(tester, details);
    final body = find.byWidgetPredicate(
      (widget) =>
          widget is SelectableText &&
          (widget.data?.contains(_modelQuote) ?? false),
    );
    await _until(tester, () => body.evaluate().length == 1);
    final preview = tester.widget<SelectableText>(body).data!;
    if (i == 0) {
      json = preview;
      full = utf8.encode(json);
      prefix = utf8.encode(
        json.substring(0, json.indexOf(_modelQuote) + '看见'.length),
      );
    }
    expect(preview, json);

    return confirm;
  }

  Future<void> revoke(ExternalSharingPolicy policy, int i) async {
    await _until(
      tester,
      () => i == 0
          ? received.isNotEmpty && received.first.isNotEmpty
          : waiting.contains(i),
    );
    expect(received[i], i == 0 ? prefix : full);
    expect(closed, isNot(contains(i)));
    final consent = policy.consents.single;
    expect(consent.purpose, ExternalSharingPurpose.translation);
    await policy.setConsent(consent, false);
    await _until(
      tester,
      () =>
          closed.contains(i) &&
          _selectableContent(endpoint.toString()).evaluate().isEmpty,
    );
    await tester.pumpAndSettle();
    expect(_selectableContent(translation), findsNothing);
    expect(received, hasLength(i + 1));
    expect(received[i], i == 0 ? prefix : full);
    debugPrintSynchronously(
      'ZP_TLS_REVOKED received=${received[i].length}/${full.length} disconnected=true responseBytes=0',
    );
  }

  Future<void> verify(AppServices services, ModelTlsFixture tls) async {
    final policy = services.externalSharingPolicy;
    final profile = (await services.modelServices.list()).single;
    final usage = BookAssistantUsageStore(
      services.books.store,
      'model-${profile.id}',
      const BookAssistantBudget(),
    );
    for (var i = 0; i < 4; i++) {
      final confirm = await review(policy, i);
      expect(received, hasLength(i));
      final reserved = await usage.usage();
      expect(reserved.requests, i);
      expect(reserved.characters, i * json.length);
      if (i == 2) {
        await interruptSave(services, confirm);
      } else {
        await _tap(tester, confirm);
        if (i < 2) await revoke(policy, i);
      }
    }
    final result = _selectableContent(translation);
    await _until(tester, () => result.evaluate().isNotEmpty);
    // Retry may reuse the connection that delivered the discarded reply.
    final connections = tls.attempts.length;
    expect(connections, inInclusiveRange(3, 4));
    await _tap(tester, find.text('预览请求'));
    await _tap(tester, find.text('读取已保存结果'));
    await _until(tester, () => result.evaluate().isNotEmpty);
    expect(_selectableContent(interrupted), findsNothing);
    expect(received, [prefix, full, full, full]);
    expect(closed, [0, 1]);
    expect(tls.attempts, List.filled(connections, endpoint));
    expect(tls.listenerErrors, isEmpty);
    final total = await usage.usage();
    expect(total.requests, 4);
    expect(total.characters, 4 * json.length);
    final saved = await savedState(services);
    expect(saved.recipe, isNull);
    expect(saved.record, containsPair('status', 'complete'));
    expect(saved.record['result'], translation);
    expect(saved.record['tokens'], [31, 7]);
    expect(saved.record['attempt'], 4);
  }

  Future<({Object? recipe, Map<String, dynamic> record})> savedState(
    AppServices services,
  ) async {
    final rows = await services.db.rows(
      "SELECT key,value FROM app_meta WHERE key GLOB 'books_assistant:*'",
    );
    final entries = {
      for (final row in rows)
        row['key'] as String: jsonDecode(row['value'] as String),
    };
    final pending = entries.keys.singleWhere(
      (k) => k.contains(':pending-model:'),
    );
    final recipe = entries.remove(pending);
    final record = entries.values.single as Map<String, dynamic>;
    if (recipe != null) {
      expect(entries.keys.single, endsWith(':${recipe['prompt']}'));
    }
    return (recipe: recipe, record: record);
  }

  Future<void> interruptSave(AppServices services, Finder confirm) async {
    final db = services.db;
    final before = await savedState(services);
    expect(before.recipe, isNotNull);
    // Fail the final write only once the reply already exists in this
    // transaction. The earlier usage reservation must survive its rollback.
    await db.customStatement('''
      CREATE TEMP TRIGGER interrupt_translation_save AFTER INSERT ON app_meta
      WHEN NEW.key GLOB 'books_assistant:*:pending-model:*'
        AND NEW.value = 'null'
        AND EXISTS (SELECT 1 FROM app_meta WHERE key GLOB 'books_assistant:*'
                    AND instr(value, '$interrupted') > 0)
      BEGIN SELECT RAISE(ABORT, 'interrupted translation save'); END
    ''');
    try {
      await _tap(tester, confirm);
      await _until(
        tester,
        () => find.text('模型任务未完成，可重新预览').evaluate().isNotEmpty,
      );
      expect(received, [prefix, full, full]);
      expect(_selectableContent(interrupted), findsNothing);
      final after = await savedState(services);
      expect(after.recipe, before.recipe);
      expect(after.record['status'], 'pending');
      expect(after.record['attempt'], 3);
      expect(after.record.containsKey('result'), isFalse);
      expect(after.record.containsKey('tokens'), isFalse);
      final policy = services.externalSharingPolicy;
      await policy.setConsent(policy.consents.single, false);
      await _until(
        tester,
        () => _selectableContent(endpoint.toString()).evaluate().isEmpty,
      );
      await tester.pumpAndSettle();
    } finally {
      await db.customStatement('DROP TRIGGER interrupt_translation_save');
    }
  }
}

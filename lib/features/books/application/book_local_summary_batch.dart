part of 'book_reading_assistant.dart';

extension BookLocalSummaryBatches on BookReadingAssistant {
  bool get supportsLocalSummaryBatch =>
      provider is ExtractiveBookAssistant &&
      !supportsCustomPrompts &&
      supports(BookAssistantPurpose.summary);

  /// The caller supplies the anchors from the same bounded source transaction.
  /// Only the built-in, in-process extractor runs while that transaction is open.
  Future<T> withLocalSummaryBatch<T>({
    required BookStore store,
    required Book book,
    required CancellationToken token,
    required Future<bool> Function() canDispatch,
    required void Function() require,
    required Future<T> Function(BookLocalSummaryBatch) run,
  }) async {
    if (!supportsLocalSummaryBatch || !store.db.hasActiveTransaction) {
      throw StateError(
        'Local summary batches require a verified read transaction',
      );
    }
    require();
    if (await store.isPrivateBook(book.id)) throw const ContentBlocked();
    final batch = BookLocalSummaryBatch._(
      this,
      store,
      book,
      token,
      canDispatch,
    );
    final result = await run(batch);
    require();
    await batch._save(require);
    require();
    return result;
  }
}

final class BookLocalSummaryBatch {
  BookLocalSummaryBatch._(
    this._assistant,
    this._store,
    this._book,
    this._token,
    this._canDispatch,
  );

  static const _purpose = BookAssistantPurpose.summary;
  static const _usageLimit = '已达到本机助手今日用量上限';
  final BookReadingAssistant _assistant;
  final BookStore _store;
  final Book _book;
  final CancellationToken _token;
  final Future<bool> Function() _canDispatch;
  late final _dispatchAllowed = _canDispatch();
  late final _records = _BookAssistantRecords(_store);
  late final _accounting = BookAssistantUsageStore(
    _store,
    _assistant.provider.id,
    _assistant.budget,
  );
  late final _usage = _accounting.usage();
  int _requests = 0;
  int _characters = 0;
  String? _pauseReason;
  String? get pauseReason => _pauseReason;

  Future<List<BookAssistantResult>?> summarize(
    List<VersionAnchor> blocks, {
    required String instruction,
    required void Function(String) check,
  }) async {
    if (pauseReason != null) return null;
    final results = <BookAssistantResult>[];
    for (final block in blocks) {
      _token.check();
      check(block.quote);
      check(instruction);
      final prompt = _assistantPrompt(
        book: _book,
        selection: block,
        namespace: _assistant.provider.id,
        purpose: _purpose,
        input: instruction,
        glossary: const [],
        template: null,
        customPrompts: false,
      );
      final text =
          (await _records.read(_book, prompt))?.result ??
          await _complete(prompt, check);
      _token.check();
      if (text == null) return null;
      _checkAssistantResult(_purpose, text, block, check);
      results.add(_result(prompt, block, text));
    }
    return results;
  }

  Future<String?> _complete(
    BookAssistantPrompt prompt,
    void Function(String) check,
  ) async {
    if (!await _dispatchAllowed) {
      _pauseReason = '当前为计费网络，摘要已暂停';
      return null;
    }
    final usage = await _usage;
    final next = _characters + prompt.characters;
    if (usage.requests + _requests >= usage.budget.requests ||
        usage.characters + next > usage.budget.characters) {
      _pauseReason = _usageLimit;
      return null;
    }
    if (_assistant._running.containsKey((_store, prompt.id))) {
      _pauseReason = '相同的摘要正在生成，稍后可继续';
      return null;
    }
    _token.check();
    final text = (await _assistant.provider.complete(prompt, _token)).trim();
    if (text.isEmpty || text.length > _maxAssistantResultLength) {
      throw const FormatException('本机助手返回的内容为空或过长');
    }
    _token.check();
    check(text);
    await _records.save(_book, prompt, result: text);
    _requests++;
    _characters = next;
    return text;
  }

  Future<void> _save(void Function() require) async {
    if (_requests == 0) return;
    require();
    if (!await _canDispatch()) {
      throw const FormatException('当前为计费网络，摘要已暂停');
    }
    require();
    await _accounting.reserve(
      _characters,
      requests: _requests,
      limitMessage: _usageLimit,
    );
  }
}

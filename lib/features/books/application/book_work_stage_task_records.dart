part of 'book_work_stage_tasks.dart';

// The original book key remains the discovery entry after conversion.
const _taskRecordFormat = 2;

extension _BookWorkStageTaskRecords on BookWorkStageTasks {
  Future<List<BookWorkStageTask>> _listTasks(
    Book book,
    void Function() check, {
    BookWorkStageDestination? edition,
    String? adoptedRevision,
  }) async {
    check();
    await store.vault.ensureLoaded();
    return store.db.transaction(() async {
      check();
      final raw = await store.readBookValue(
        book,
        BookWorkStageTasks.storageKey(book),
      );
      check();
      if (raw == _taskRecordFormat) {
        return _indexedTasks(
          book,
          check,
          edition: edition,
          adoptedRevision: adoptedRevision,
        );
      }
      final legacy = _decodeLegacy(raw, check);
      return _recentFirst(
        legacy.where((item) => _matchesEdition(item, edition, adoptedRevision)),
      );
    });
  }

  Future<List<BookWorkStageTask>> _readLegacy(
    Book book,
    void Function() check,
  ) async {
    check();
    final raw = await store.readBookValue(
      book,
      BookWorkStageTasks.storageKey(book),
    );
    check();
    return _decodeLegacy(raw, check);
  }

  List<BookWorkStageTask> _decodeLegacy(Object? raw, void Function() check) {
    if (raw == null || raw == _taskRecordFormat) return const [];
    if (raw is! List) throw BookWorkStageTask._invalid;
    final ids = <String>{};
    final jobs = <BookWorkStageTask>[];
    for (final row in raw) {
      check();
      final task = BookWorkStageTask._decode(row);
      if (!ids.add(task.id)) throw BookWorkStageTask._invalid;
      jobs.add(task);
    }
    return jobs;
  }

  BookWorkStageTask _requireTask(
    Iterable<BookWorkStageTask> tasks,
    String id,
  ) =>
      tasks.where((task) => task.id == id).firstOrNull ??
      (throw const FormatException('此阶段任务已不存在'));

  Future<BookWorkStageTask?> _readRecord(
    Book book,
    String id,
    void Function() check,
  ) async {
    check();
    final key = BookWorkStageTasks.storageKey(book, taskId: id);
    final raw = await store.readBookValue(book, key);
    check();
    return raw == null ? null : _decodeRecord(book, key, raw);
  }

  BookWorkStageTask _decodeRecord(Book book, String key, Object? raw) {
    final task = BookWorkStageTask._decode(raw);
    if (BookWorkStageTasks.storageKey(book, taskId: task.id) != key) {
      throw BookWorkStageTask._invalid;
    }
    return task;
  }

  Future<List<BookWorkStageTask>> _indexedTasks(
    Book book,
    void Function() check, {
    BookWorkStageDestination? edition,
    String? adoptedRevision,
  }) async {
    check();
    final prefix = BookWorkStageTasks._recordPrefix(book);
    if (await store.isPrivateBook(book.id)) {
      return _privateTasks(book, prefix, edition, adoptedRevision, check);
    }
    final filter = switch ((edition, adoptedRevision)) {
      (final edition?, _) => (
        sql:
            r" AND json_extract(value,'$.branch')=? AND json_extract(value,'$.head')=?"
            r" AND json_extract(value,'$.adopted') IS NULL",
        args: [edition.branch, edition.revision],
      ),
      (_, final revision?) => (
        sql: r" AND json_extract(value,'$.adopted[1]')=?",
        args: [revision],
      ),
      _ => (sql: '', args: const <String>[]),
    };
    final rows = await store.db.rows(
      'SELECT key,value FROM app_meta WHERE key GLOB ?${filter.sql}',
      ['$prefix*', ...filter.args],
    );
    check();
    final jobs = <BookWorkStageTask>[];
    for (final row in rows) {
      check();
      final task = _decodeRecord(
        book,
        row['key'] as String,
        jsonDecode(row['value'] as String),
      );
      if (_matchesEdition(task, edition, adoptedRevision)) jobs.add(task);
    }
    return _recentFirst(jobs);
  }

  Future<List<BookWorkStageTask>> _privateTasks(
    Book book,
    String prefix,
    BookWorkStageDestination? edition,
    String? adoptedRevision,
    void Function() check,
  ) async {
    final vault = store.vault;
    if (!vault.unlocked) return const [];
    final session = vault.captureSession();
    final keys = await store.bookValueSuffixes(book, prefix);
    final jobs = <BookWorkStageTask>[];
    for (final suffix in keys) {
      check();
      vault.checkSession(session);
      final key = '$prefix$suffix';
      final task = _decodeRecord(book, key, await vault.readStrict(key));
      if (_matchesEdition(task, edition, adoptedRevision)) jobs.add(task);
    }
    check();
    vault.checkSession(session);
    return _recentFirst(jobs);
  }

  bool _matchesEdition(
    BookWorkStageTask task,
    BookWorkStageDestination? edition,
    String? adoptedRevision,
  ) =>
      (adoptedRevision == null || task.adopted?.revision == adoptedRevision) &&
      (edition == null ||
          (task.branchId == edition.branch &&
              task.head == edition.revision &&
              task.adopted == null));

  List<BookWorkStageTask> _recentFirst(Iterable<BookWorkStageTask> tasks) =>
      tasks.toList()..sort((a, b) => b.updated.compareTo(a.updated));

  Future<void> _ensureRecords(Book book, void Function() check) async {
    final raw = await store.readBookValue(
      book,
      BookWorkStageTasks.storageKey(book),
    );
    check();
    if (raw == _taskRecordFormat) return;
    await _writeRecordIndex(book, _decodeLegacy(raw, check), check);
  }

  // All records and the discovery marker change within the caller's write.
  Future<void> _writeRecordIndex(
    Book book,
    List<BookWorkStageTask> tasks,
    void Function() check,
  ) async {
    if (await store.isPrivateBook(book.id)) {
      for (final task in tasks) {
        check();
        await _saveRecord(book, task);
      }
    } else if (tasks.isNotEmpty) {
      final rows = <List<Object>>[];
      for (final task in tasks) {
        check();
        rows.add([
          BookWorkStageTasks.storageKey(book, taskId: task.id),
          task._encode(),
        ]);
      }
      await store.db.write(
        r"INSERT INTO app_meta(key,value) SELECT json_extract(value,'$[0]'),"
        r"json_extract(value,'$[1]') FROM json_each(?)",
        [jsonEncode(rows)],
      );
    }
    check();
    await store.writeBookValue(
      book,
      BookWorkStageTasks.storageKey(book),
      _taskRecordFormat,
    );
  }

  Future<void> _saveRecord(Book book, BookWorkStageTask task) =>
      store.writeBookValue(
        book,
        BookWorkStageTasks.storageKey(book, taskId: task.id),
        task._encode(),
      );
}

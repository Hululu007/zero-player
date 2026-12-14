part of 'publication_library.dart';

extension PublicationEditionHistory on PublicationLibrary {
  PublicationEditionSession editionsFor(PublicationOpened document) =>
      PublicationEditionSession._(this, document);

  Future<RichWorkHistory> readEditionHistory(Book book) async =>
      RichWorkHistory.fromJson(
        await legacy.readBookValue(book, _editionHistoryKey(book)),
        book.uri.path,
      );

  Future<void> restoreEditionHistory(
    Book book,
    RichWorkHistory incoming,
  ) async {
    requireWorkAccess(book);
    incoming.requireAllowed(requireImport);
    final current = await readEditionHistory(book);
    final merged = current.merge(incoming);
    if (jsonEncode(current.toJson()) != jsonEncode(merged.toJson())) {
      merged.requireAllowed(requireImport);
      await _writeEditionHistory(book, merged);
    }
  }

  String _editionHistoryKey(Book book) => 'books_variants:${book.id}:rich-work';

  Future<void> _writeEditionHistory(Book book, RichWorkHistory history) =>
      legacy.writeBookValue(book, _editionHistoryKey(book), history.toJson());
}

typedef PublicationEditionFile = ({
  Uint8List bytes,
  List<RichSection>? richSections,
  List<({String title, String text})>? textSections,
});

/// Keeps editor and reader operations within the same leased original and current
/// publication and vault permissions. No edition ever writes to the original.
final class PublicationEditionSession {
  PublicationEditionSession._(this._library, this.document)
    : _private = _library.legacy.vault.isPrivate(document.book.id),
      _session = _library.legacy.vault.isPrivate(document.book.id)
          ? _library.legacy.vault.captureSession()
          : null;

  final PublicationLibrary _library;
  final PublicationOpened document;
  final bool _private;
  final int? _session;

  Book get book => document.book;
  List<String> get chapters => document.admission.chapters;
  late final format = PublicationFormat.values.byName(book.documentFormat);
  bool get editable =>
      format.supportsEditions &&
      document.admission.hasText &&
      !document.admission.password;
  bool get exportAllowed =>
      allowed &&
      !_private &&
      !_library.policy.supervision.enabled &&
      !_library.policy.supervision.corrupted;

  bool get allowed {
    if (!document.allowed() ||
        !editable ||
        _private != _library.legacy.vault.isPrivate(book.id)) {
      return false;
    }
    if (_session case final session?) {
      try {
        _library.legacy.vault.checkSession(session);
      } on VaultLockedException {
        return false;
      }
    }
    return true;
  }

  void check() {
    if (!allowed) throw const PublicationFailure(PublicationProblem.blocked);
  }

  void requireText(String text) {
    check();
    if (!_library.policy.textAllowed(text)) {
      throw const PublicationFailure(PublicationProblem.blocked);
    }
  }

  Future<RichWorkHistory> history() async {
    check();
    final history = await _library.readEditionHistory(book);
    history.requireSections(chapters.length);
    history.requireAllowed(requireText);
    check();
    return history;
  }

  Future<RichWorkHistory> adopt(
    RichTextEdit edit, {
    RichWorkBranch? branch,
    String? newName,
    required void Function() visible,
  }) => _guard(visible, (active) async {
    final patch = RichWorkPatch.fromEdit(edit);
    final current = await history();
    final base = branch == null ? current.create(newName ?? '') : current;
    final selected = branch ?? base.named(newName!);
    final next = base.adopt(selected, patch);
    next.requireAllowed(requireText);
    next.requireSections(chapters.length);
    final head = next.branches[selected.id]!.head!;
    await _build(next.view(head), active);
    return _commit(current, next, active);
  });

  Future<RichWorkHistory> fork(
    String name,
    String revision,
    void Function() visible,
  ) => _guard(visible, (active) async {
    final current = await history();
    final next = current.create(name, from: revision);
    next.requireAllowed(requireText);
    return _commit(current, next, active);
  });

  Future<RichWorkHistory> saveStory(
    RichWorkBranch branch,
    int section,
    BookStoryEntry entry, {
    String? expected,
    bool? locked,
    required void Function() visible,
  }) => _guard(visible, (active) async {
    final current = await history();
    final next = current.saveStory(
      branch,
      section,
      entry,
      expected: expected,
      locked: locked,
    );
    next.requireSections(chapters.length);
    next.requireAllowed(requireText);
    return _commit(current, next, active);
  });

  Future<PublicationEditionFile> build(
    String revision,
    void Function() visible, {
    bool includeText = false,
  }) => _guard(visible, (active) async {
    final current = await history();
    return _build(current.view(revision), active, includeText: includeText);
  });

  Future<T> _guard<T>(
    void Function() visible,
    Future<T> Function(void Function()) run,
  ) async {
    final vault = _library.legacy.vault;
    final policy = _library.policy;
    var revoked = false;
    void changed() {
      if (!allowed) revoked = true;
    }

    void active() {
      visible();
      if (revoked) throw const PublicationFailure(PublicationProblem.blocked);
      check();
    }

    policy.addListener(changed);
    vault.addListener(changed);
    try {
      active();
      return await run(active);
    } finally {
      policy.removeListener(changed);
      vault.removeListener(changed);
    }
  }

  Future<PublicationEditionFile> _build(
    RichWorkView version,
    void Function() visible, {
    bool includeText = false,
  }) async {
    visible();
    check();
    final bytes = await readLocalBookBytes(document.file);
    if (sha256.convert(bytes).toString() != book.uri.path) {
      throw const FormatException('原文件已变化，请重新打开图书');
    }
    visible();
    check();
    if (format == PublicationFormat.pdf) {
      return _buildPdf(
        bytes,
        version.patches,
        visible,
        includeText: includeText,
      );
    }
    final result = format.isKindle
        ? await buildKindleEdition(bytes, version.patches)
        : await buildEpubEdition(bytes, version.patches);
    if (result.bytes.length > format.maxBytes) {
      throw const FormatException('修改版超过原格式的文件大小限制');
    }
    for (final text in result.changed) {
      requireText(text);
    }
    for (final section in result.sections) {
      requireText(section.title);
      requireText(section.text);
    }
    visible();
    check();
    return (
      bytes: result.bytes,
      richSections: result.sections,
      textSections: includeText
          ? [
              for (final section in result.sections)
                (title: section.title, text: section.text),
            ]
          : null,
    );
  }

  Future<PublicationEditionFile> _buildPdf(
    Uint8List bytes,
    List<RichWorkPatch> patches,
    void Function() active, {
    required bool includeText,
  }) async {
    final result = await buildPdfEdition(
      bytes,
      patches,
      active,
      includeText: includeText,
    );
    for (final text in result.changed) {
      requireText(text);
    }
    final sections = <({String title, String text})>[];
    if (result.pageTexts case final pages?) {
      if (pages.length != chapters.length) {
        throw const FormatException('PDF 页数与原件目录不一致');
      }
      for (final (index, text) in pages.indexed) {
        requireText(text);
        sections.add((title: chapters[index], text: text));
      }
    }
    active();
    return (
      bytes: result.bytes,
      richSections: null,
      textSections: includeText ? sections : null,
    );
  }

  Future<RichWorkHistory> _commit(
    RichWorkHistory previous,
    RichWorkHistory next,
    void Function() visible,
  ) => _library.store.db.atomic(
    () async {
      void active() {
        visible();
        check();
      }

      active();
      final current = await _library.readEditionHistory(book);
      if (jsonEncode(previous.toJson()) != jsonEncode(current.toJson())) {
        throw const FormatException('分支已变化，请重新打开');
      }
      _library.store.db.beforeCommit(active);
      await _library._writeEditionHistory(book, next);
      active();
      return next;
    },
    tables: {'app_meta'},
    metadataDomains: {MetadataDomain.books},
  );
}

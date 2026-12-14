part of 'publications_page.dart';

extension _PublicationReaderFlow on _PublicationsPageState {
  Future<void> _read(PublicationHolding item) => _withPdfPassword((
    password,
  ) async {
    final wrap = _overlayGuard();
    final document = await _module.library.open(
      item,
      CancellationToken(),
      password: password,
    );
    try {
      if (!mounted || !_module.publicationsEnabled || !document.allowed()) {
        return;
      }
      final editions =
          item.format.supportsEditions &&
              item.bytes <= maxLocalBookBytes &&
              document.admission.hasText &&
              !document.admission.password
          ? _module.library.editionsFor(document)
          : null;
      final editionChanges = editions == null ? null : _editionChanges;
      final reflow =
          item.format == PublicationFormat.epub || item.format.isKindle;
      final access = _module.reading.access(
        document.book,
        publicationReaderChapters(document.book, document.admission.chapters),
        document.allowed,
        document.admission.hasText,
        password,
        questionSource:
            item.format == PublicationFormat.pdf ||
                reflow && document.admission.hasText
            ? (digest: item.digest, bytes: item.bytes)
            : null,
        exportReflow: reflow
            ? (edit, canonicalText, check) => _module.output.exportTextRevision(
                item,
                document,
                edit,
                check,
                canonicalText: canonicalText,
              )
            : null,
        exportPdf: item.format == PublicationFormat.pdf
            ? (edit, check) =>
                  _module.output.exportTextRevision(item, document, edit, check)
            : null,
      );
      final route = BookPageRoute<void>(
        edgeBack: false,
        builder: (_) => wrap(
          RichReaderPage(
            repository: widget.books,
            book: document.book,
            file: document.file,
            platform: widget.platform,
            document: access,
            documentChanges: _module.publicationAccessChanges,
            preparedSections: document.admission.richSections,
            adoptDraft: editions == null
                ? null
                : (dialog, edit, check) => adoptPublicationDraft(
                    dialog,
                    editions,
                    edit,
                    check,
                    editionChanges!,
                  ),
          ),
        ),
      );
      await Navigator.of(context, rootNavigator: true).push(route);
      await route.completed;
    } finally {
      await _module.space.unlease(document.lease);
    }
  });

  Listenable get _editionChanges => Listenable.merge([
    _module.publicationAccessChanges,
    widget.books.policy,
    widget.books.store.vault,
  ]);

  Future<void> _readPublicationEditions(PublicationHolding item) =>
      _withPdfPassword((password) async {
        final document = await _module.library.open(
          item,
          CancellationToken(),
          password: password,
        );
        try {
          final session = _module.library.editionsFor(document);
          if (mounted && document.allowed() && !session.editable) {
            _notice('当前图书没有可以采用到分支的正文');
            return;
          }
          if (!mounted || !session.allowed) return;
          final changes = _editionChanges;
          final position = await _module.reading.position(
            document.book,
            () => session.allowed,
          );
          if (!mounted || !session.allowed) return;
          await showPublicationEditionHistory(
            context,
            session: session,
            changes: changes,
            readThrough: position?.index ?? 0,
            read: (dialog, revision, label, section, visible) =>
                _openPublicationEdition(
                  dialog,
                  session,
                  changes,
                  revision,
                  label,
                  section,
                  visible,
                ),
            save: (revision, label, visible, format) =>
                _module.output.exportEdition(
                  item,
                  session,
                  revision,
                  label,
                  visible,
                  textFormat: format,
                ),
          );
        } finally {
          await _module.space.unlease(document.lease);
        }
      });

  Future<void> _openPublicationEdition(
    BuildContext dialog,
    PublicationEditionSession session,
    Listenable changes,
    String revision,
    String label,
    int section,
    void Function() visible,
  ) async {
    final result = await session.build(revision, visible);
    if (!mounted || !dialog.mounted || !session.allowed) return;
    final chapters = publicationReaderChapters(session.book, session.chapters);
    final access = RichDocumentAccess(
      chapters: chapters,
      isAllowed: () => session.allowed,
      readOnly: true,
      loadPosition: () async => null,
      savePosition: (_) async {},
      loadNotes: () async => const [],
      addNote: (_, _, _) async {},
      deleteNote: (_) async {},
    );
    final wrap = _overlayGuard();
    final route = BookPageRoute<void>(
      edgeBack: false,
      builder: (_) => wrap(
        RichReaderPage(
          repository: widget.books,
          book: session.book,
          file: session.document.file,
          initial: chapters[section],
          platform: widget.platform,
          document: access,
          documentChanges: changes,
          preparedSections: result.richSections,
          pdfEdition: session.format == PublicationFormat.pdf
              ? (id: revision, bytes: result.bytes)
              : null,
          editionLabel: label,
        ),
      ),
    );
    await Navigator.of(dialog, rootNavigator: true).push(route);
    await route.completed;
  }
}

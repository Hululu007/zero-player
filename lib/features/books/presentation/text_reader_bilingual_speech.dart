part of 'book_reader_page.dart';

typedef _AdoptedSpeechText = ({
  String body,
  AdoptedChapterTranslation translation,
});

extension _TextReaderBilingualSpeech on _BookReaderPageState {
  BookBilingualSpeech _bookBilingualSpeech(
    CancellationToken token,
    Listenable changes,
  ) => BookBilingualSpeech(
    books: _books,
    book: widget.book,
    lifetime: token,
    style: _style,
    accessChanges: changes,
    canDispatch: _canDispatchReaderTask,
  );

  Future<BilingualSpeechChapterTurn?> _showAdoptedSpeech(
    BuildContext dialog,
    BookChapter chapter,
    _AdoptedSpeechText text,
    ReaderOfflineSpeech Function() createSpeech,
    bool Function() allowed, {
    int initialBlock = 0,
    BilingualSpeechResume? resume,
  }) {
    final token = _token;
    if (token == null) return Future.value(null);
    final translation = text.translation;
    final books = _books;
    final book = widget.book;
    final work = widget.workReading;
    final sourceDigest = versionTextDigest(text.body);
    final translationProof = (
      language: translation.language,
      digest: translation.digest,
    );
    final previous = _adjacentSpeechChapter(-1) != null;
    final next = _adjacentSpeechChapter(1) != null;
    return _bookBilingualSpeech(token, _excerptChanges).show(
      dialog,
      chapter,
      [
        for (final block in translation.blocks)
          (
            original: text.body.substring(block.start, block.end),
            translated: block.text,
          ),
      ],
      createSpeech,
      allowed,
      versionTextDigest(
        jsonEncode([
          'adopted-translation',
          chapter.id,
          work?.scope,
          translation.digest,
        ]),
      ),
      (active, check) =>
          _validateAdoptedModelSpeech(chapter, text, work, active, check),
      initialBlock: initialBlock,
      neighbors: (previous: previous, next: next),
      resume: resume,
      prepareDeparture: (active) => prepareBookSpeechBackground(
        books,
        book,
        chapter,
        active,
        work: work,
        translation: translationProof,
        matchesSource: (body) => versionTextDigest(body) == sourceDigest,
      ),
      validateLocal: (caller) =>
          withLinkedCancellation(token, caller, (active) async {
            final current = await _loadAdoptedSpeechText(
              chapter,
              translation.language,
              active,
              () {
                if (!allowed()) throw const RequestCancelled();
              },
            );
            _requireSpeechRevision(text, current);
          }),
    );
  }

  Future<void> _continueAdoptedSpeech(
    String language,
    BilingualSpeechChapterTurn first,
  ) async {
    final createSpeech = _books.readerSpeech;
    if (createSpeech == null) return;
    BilingualSpeechChapterTurn? turn = first;
    while (mounted && turn != null) {
      final target = await _moveToAdoptedSpeechChapter(
        language,
        turn.direction,
      );
      if (target == null || !mounted || !target.allowed()) return;
      turn = await _showAdoptedSpeech(
        context,
        target.chapter,
        target.text,
        createSpeech,
        target.allowed,
        resume: turn.resume,
      );
    }
  }

  Future<
    ({BookChapter chapter, _AdoptedSpeechText text, bool Function() allowed})?
  >
  _moveToAdoptedSpeechChapter(String language, int direction) async {
    final chapter = _adjacentSpeechChapter(direction);
    var token = _token;
    if (chapter == null ||
        token == null ||
        _speechChapterHandoff != null ||
        !_adoptedTranslationsAvailable) {
      return null;
    }
    final handoff = _speechChapterHandoff = CancellationToken();
    final access = _captureSpeechChapterAccess(handoff);
    final lease = _books.downloadGuard.lease();
    bool current() => access(token) && lease == _books.downloadGuard.lease();
    void check() {
      if (!current()) throw const RequestCancelled();
      _books.requireBook(widget.book, chapter);
    }

    try {
      await withLinkedCancellation(
        token,
        handoff,
        (active) => _loadAdoptedSpeechText(chapter, language, active, check),
      );
      check();
      _stopAutomation();
      _preloader.cancel();
      final opening = _open(chapter, savedTextOnly: true);
      final opened = token = _token!;
      await opening;
      if (!current() || !_adoptedTranslationsAvailable) return null;
      final allowed = _captureAdoptedAccess(chapter, _text, opened);
      final text = await withLinkedCancellation(
        opened,
        handoff,
        (active) => _loadAdoptedSpeechText(chapter, language, active, check),
      );
      check();
      if (!allowed()) return null;
      if (_chapterPresentation(chapter.title, text.body).text != _text) {
        throw const FormatException('正文显示版本已变化，请重新打开译文');
      }
      return (chapter: chapter, text: text, allowed: allowed);
    } on RequestCancelled {
      return null;
    } on VaultLockedException {
      return null;
    } on ContentBlocked catch (error) {
      if (current()) _readerNotice(error.message);
      return null;
    } on FormatException catch (error) {
      if (current()) _readerNotice(error.message);
      return null;
    } on Exception {
      if (current()) _readerNotice('目标章节的双语朗读暂不可用');
      return null;
    } finally {
      if (identical(_speechChapterHandoff, handoff)) {
        _speechChapterHandoff = null;
      }
    }
  }

  Future<_AdoptedSpeechText> _loadAdoptedSpeechText(
    BookChapter chapter,
    String language,
    CancellationToken token,
    void Function() check,
  ) => _books.runChapterModelWork(
    token,
    (active) => _books.store.db.transaction(() async {
      void require() {
        active.check();
        check();
        _books.requireBook(widget.book, chapter);
      }

      require();
      final body = await _readAdoptedBody(chapter, active, require);
      final translation = await _readAdoptedSpeechTranslation(
        chapter,
        body,
        language,
        require,
      );
      require();
      return (body: body, translation: translation);
    }),
  );

  Future<AdoptedChapterTranslation> _readAdoptedSpeechTranslation(
    BookChapter chapter,
    String body,
    String language,
    void Function() check,
  ) async {
    final available = await BookAdoptedTranslations(
      _books,
    ).load(widget.book, chapter, body, check);
    return available.where((item) => item.language == language).firstOrNull ??
        (throw const FormatException('此章当前正文没有该语言的可读已采用译文'));
  }

  void _requireSpeechRevision(
    _AdoptedSpeechText expected,
    _AdoptedSpeechText current,
  ) {
    if (current.body != expected.body) {
      throw const FormatException('原文显示版本已变化');
    }
    if (current.translation.digest != expected.translation.digest) {
      throw const FormatException('已采用译文已变化，请重新打开译文');
    }
  }

  Future<String> _validateAdoptedModelSpeech(
    BookChapter chapter,
    _AdoptedSpeechText expected,
    BookWorkReading? work,
    CancellationToken active,
    void Function() check,
  ) async {
    final String proof;
    final String body;
    if (work == null) {
      final snapshot = await BookReadingSnapshotReader(
        _books,
      ).read(widget.book, chapter, active);
      body = snapshot.body;
      proof = snapshot.chapter.displayVersion;
    } else {
      final reading = await work.read(chapter, active);
      if (reading.adopted || work.recovered != null) {
        throw const FormatException('此版本的译文仅支持本机朗读');
      }
      body = reading.body;
      proof = work.scope;
    }
    check();
    final translation = await _readAdoptedSpeechTranslation(
      chapter,
      body,
      expected.translation.language,
      check,
    );
    _requireSpeechRevision(expected, (body: body, translation: translation));
    return proof;
  }
}

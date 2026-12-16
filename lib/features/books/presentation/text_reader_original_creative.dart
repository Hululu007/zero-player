part of 'book_reader_page.dart';

extension _TextReaderOriginalCreative on _BookReaderPageState {
  bool get _originalCreativeAvailable =>
      widget.workReading == null && _images.isEmpty && _verifiedChapterReady;

  Future<void> _openOriginalCreative([ReadingRange? selection]) =>
      _openTextExcerpt(selection, initialAction: _ExcerptAction.creative);

  ReadingRange _originalCreativeRange(
    BookReadingSnapshot snapshot,
    ({String text, int bodyStart, int sourceStart}) rendered,
  ) {
    final progress = _progress.value;
    final position =
        progress.offset ?? (progress.fraction * rendered.text.length).round();
    final offset = rendered.sourceStart - rendered.bodyStart;
    final anchor = snapshot.blockNear(
      position + offset,
      BookCreativeDrafts.maxTextLength,
      visibleFrom: rendered.sourceStart,
    );
    final (:start, :end) = snapshot.locate(anchor);
    return (start: start - offset, end: end - offset);
  }

  Future<void> _openVerifiedDraft(
    _TextExcerpt excerpt,
    Listenable access,
    void Function(String) check, {
    BookAiRewrite? rewrite,
  }) async {
    final anchor = excerpt.anchor;
    if (anchor.quote.length > BookCreativeDrafts.maxTextLength) {
      throw const FormatException('请缩小试写选区');
    }
    final _WorkDraftSource source = (
      work: null,
      chapter: excerpt.chapter,
      anchor: anchor,
      check: check,
      verifyDisplay: excerpt.validateSource,
      token: excerpt.token,
    );
    final assistant = _books.readingAssistant;
    final scoped =
        _configuredTrialAvailable(null) ||
        assistant?.supports(BookAssistantPurpose.creativeDirections) == true ||
        rewrite != null &&
            assistant?.supports(BookAssistantPurpose.creative) == true;
    BookWorkBranch? adopted;
    await showBookCreativeDraft(
      context,
      BookCreativeDrafts(
        store: _books.store,
        book: widget.book,
        selection: anchor,
        check: check,
        validateSource: excerpt.validateSource,
      ),
      location: excerpt.chapter.title,
      accessChanges: access,
      confirmCopy: false,
      generate: _quickOriginalTrial(source, assistant),
      scopedTrial: scoped
          ? (dialog, caller, guard, input) => _runScopedWorkTrial(
              dialog,
              source,
              caller,
              guard,
              rewrite: rewrite,
              input: input,
            )
          : null,
      initialInstruction: rewrite?.instruction,
      closeOnAdoption: true,
      adopt: (dialog, draft) async {
        adopted = await _adoptWorkDraft(
          dialog,
          source,
          null,
          draft,
          excerpt.current,
        );
        return adopted != null;
      },
    );
    if (adopted case final edition? when mounted && excerpt.current()) {
      _endSelectionForTurn();
      await _openAdoptedWorkDraft(
        excerpt.chapter,
        edition,
        excerpt.token,
        excerpt.current,
        offset: excerpt.visible.start,
        rewrite: rewrite,
      );
    }
  }

  GenerateBookCreativeDraft? _quickOriginalTrial(
    _WorkDraftSource source,
    BookReadingAssistant? assistant,
  ) {
    const purpose = BookAssistantPurpose.creative;
    if (assistant == null || !assistant.supports(purpose)) return null;
    return (direction, caller) =>
        withLinkedCancellation(source.token, caller, (request) async {
          final result = await assistant.run(
            store: _books.store,
            book: widget.book,
            selection: source.anchor,
            purpose: purpose,
            input: direction,
            token: request,
            check: source.check,
            validateSource: () => source.verifyDisplay(request),
            promptTemplate: await assistant.activeTemplate(
              _books.store,
              widget.book,
              purpose,
              () => source.check(source.anchor.quote),
            ),
            beforeDispatch: _requireOriginalTrialNetwork,
          );
          return result.text;
        });
  }

  Future<void> _requireOriginalTrialNetwork() async {
    if (!await _canDispatchReaderTask()) {
      throw const FormatException('当前为计费网络，试写已暂停');
    }
  }
}

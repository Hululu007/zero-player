part of 'rich_reader_page.dart';

typedef _EpubMatch = ({int section, ReadingRange range, ReadingRange preview});

extension _RichReaderEpubSearch on _RichReaderState {
  ReadingRange? get _activeEpubRange {
    final index = _activeMatch;
    if (index == null) return null;
    final match = _epubMatches[index];
    return match.section == _index ? match.range : null;
  }

  List<ReadingRange>? get _activeEpubParts {
    final index = _activeMatch;
    if (index == null) return null;
    final match = _epubMatches[index];
    if (match.section != _index) return null;
    final (:start, :end) = match.preview;
    return _epubIndex[match.section]!.sourceParts(start, end);
  }

  void _clearEpubSearch() {
    _searchDebounce?.cancel();
    _epubSearchRevision++;
    _activeMatch = null;
    _epubMatches = [];
    _findingEpub = false;
  }

  void _updateSearch(String value) {
    final query = value
        .replaceAll('\u0000', ' ')
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ');
    if (query == _query) return;
    if (_isPdf) {
      _update(() => _query = query);
      if (query.isEmpty) {
        _searcher?.resetTextSearch();
      } else {
        _searcher?.startTextSearch(query);
      }
      return;
    }
    _update(() {
      _clearEpubSearch();
      _query = query;
      _findingEpub = query.isNotEmpty;
    });
    if (query.isEmpty) return;
    final revision = _epubSearchRevision;
    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
      unawaited(_findEpubMatches(query, revision));
    });
  }

  Future<void> _findEpubMatches(String query, int revision) async {
    final sections = _sections!;
    final pattern = RegExp(
      RegExp.escape(query),
      caseSensitive: false,
      unicode: true,
    );
    final matches = <_EpubMatch>[];
    final budget = Stopwatch()..start();
    bool valid() =>
        mounted && _canAccessReader && revision == _epubSearchRevision;
    for (final (index, section) in sections.indexed) {
      if (!valid()) return;
      final text = _epubIndex.putIfAbsent(
        index,
        () => EpubSource.searchText(section.html),
      );
      for (final match in pattern.allMatches(text.text)) {
        matches.add((
          section: index,
          range: text.sourceRange(match.start, match.end),
          preview: (start: match.start, end: match.end),
        ));
        if (budget.elapsedMilliseconds >= 12) {
          await Future<void>.delayed(Duration.zero);
          if (!valid()) return;
          budget.reset();
        }
      }
      if (budget.elapsedMilliseconds >= 12) {
        await Future<void>.delayed(Duration.zero);
        budget.reset();
      }
    }
    if (!valid()) return;
    _update(() {
      _epubMatches = matches;
      _findingEpub = false;
    });
  }

  void _openMatch(int index) {
    if (!_canAccessReader || index < 0 || index >= _epubMatches.length) return;
    final match = _epubMatches[index];
    _activeMatch = index;
    _stop();
    _openSection(match.section, offset: match.range.start);
    _readingFocus.requestFocus();
  }

  Widget _searchResults() {
    if (_findingEpub) return const Center(child: CircularProgressIndicator());
    if (_epubMatches.isEmpty) return const Center(child: Text('没有匹配结果'));
    final theme = Theme.of(context);
    final results = ListView.builder(
      itemCount: _epubMatches.length,
      itemBuilder: (_, i) {
        final match = _epubMatches[i];
        final text = _epubIndex[match.section]!.text;
        final (:start, :end) = match.preview;
        final before = _textBoundary(text, (start - 32).clamp(0, start));
        final after = _textBoundary(text, (end + 58).clamp(end, text.length));
        return ListTile(
          selected: i == _activeMatch,
          title: Text(_sections![match.section].title),
          subtitle: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: text.substring(before, start).replaceAll('\u0000', ' '),
                ),
                TextSpan(
                  text: text.substring(start, end),
                  style: TextStyle(
                    backgroundColor: theme.colorScheme.tertiaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                TextSpan(
                  text: text.substring(end, after).replaceAll('\u0000', ' '),
                ),
              ],
            ),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _openMatch(i),
        );
      },
    );
    final active = _activeMatch;
    return active == null
        ? results
        : Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text('第 ${active + 1} / ${_epubMatches.length} 项'),
              ),
              Expanded(child: results),
            ],
          );
  }

  Widget _matchNavigation(ReaderPalette palette) {
    final index = _activeMatch!;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: '上一个结果',
              onPressed: index > 0 ? () => _openMatch(index - 1) : null,
              icon: const Icon(Icons.keyboard_arrow_up),
            ),
            Expanded(
              child: Text(
                '${index + 1} / ${_epubMatches.length} 项',
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            IconButton(
              tooltip: '下一个结果',
              onPressed: index + 1 < _epubMatches.length
                  ? () => _openMatch(index + 1)
                  : null,
              icon: const Icon(Icons.keyboard_arrow_down),
            ),
            IconButton(
              tooltip: '退出检索导航',
              onPressed: () {
                _searchInput.clear();
                _updateSearch('');
              },
              icon: const Icon(Icons.close),
            ),
          ],
        ),
        _epubFooter(palette),
      ],
    );
  }
}

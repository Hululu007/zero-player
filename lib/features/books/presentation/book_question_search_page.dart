import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_question_search.dart';
import '../domain/book_question_answer.dart';

typedef SearchQuestionChapters =
    Future<BookQuestionSearchResult> Function(
      BookQuestionSearch search,
      int through,
      CancellationToken token,
      void Function(int checked, int eligible) progress,
    );

Future<BookQuestionScope?> chooseBookQuestionSearch(
  BuildContext context, {
  required int chapterCount,
  required bool Function() allowed,
  required Listenable changes,
  required SearchQuestionChapters scan,
  BookQuestionUnit unit = BookQuestionUnit.chapter,
}) => Navigator.of(context, rootNavigator: true).push<BookQuestionScope>(
  MaterialPageRoute(
    builder: (_) => ListenableBuilder(
      listenable: changes,
      builder: (context, _) => allowed()
          ? _QuestionSearchPage(chapterCount, allowed, scan, unit)
          : Scaffold(
              appBar: AppBar(title: const Text('检索正文问答')),
              body: const Center(child: Text('当前作品的阅读权限已变化')),
            ),
    ),
  ),
);

final class _QuestionSearchPage extends StatefulWidget {
  const _QuestionSearchPage(
    this.chapterCount,
    this.allowed,
    this.scan,
    this.unit,
  );

  final int chapterCount;
  final bool Function() allowed;
  final SearchQuestionChapters scan;
  final BookQuestionUnit unit;

  @override
  State<_QuestionSearchPage> createState() => _QuestionSearchPageState();
}

final class _QuestionSearchPageState extends State<_QuestionSearchPage> {
  final _keywords = TextEditingController();
  final _lastRead = TextEditingController();
  final _selected = <int>{};
  bool _entireBook = false;
  CancellationToken? _active;
  BookQuestionSearchResult? _result;
  String? _message;
  int _checked = 0, _eligible = 0;

  int? get _through {
    final number = _entireBook
        ? widget.chapterCount
        : int.tryParse(_lastRead.text);
    return number != null && number >= 1 && number <= widget.chapterCount
        ? number
        : null;
  }

  bool get _canSearch => _keywords.text.trim().isNotEmpty && _through != null;

  @override
  void dispose() {
    _active?.cancel();
    _keywords.dispose();
    _lastRead.dispose();
    super.dispose();
  }

  void _clearResults() {
    _active?.cancel();
    _active = null;
    _result = null;
    _message = null;
    _selected.clear();
  }

  void _scope(bool entire) {
    if (_entireBook == entire) return;
    setState(() {
      _entireBook = entire;
      _clearResults();
    });
  }

  Future<void> _search() async {
    if (!_canSearch || !widget.allowed() || _active != null) return;
    FocusScope.of(context).unfocus();
    final token = CancellationToken();
    setState(() {
      _clearResults();
      _active = token;
      _checked = _eligible = 0;
    });
    bool current() => mounted && identical(_active, token) && widget.allowed();
    try {
      final result = await widget.scan(
        BookQuestionSearch(_keywords.text),
        _through!,
        token,
        (checked, eligible) {
          if (current()) {
            setState(() {
              _checked = checked;
              _eligible = eligible;
            });
          }
        },
      );
      if (current()) setState(() => _result = result);
    } on RequestCancelled {
      if (current()) setState(() => _message = '检索已停止，可以重新开始');
    } on FormatException catch (error) {
      if (current()) setState(() => _message = error.message);
    } on Exception {
      if (current()) setState(() => _message = '无法核对离线正文，请稍后重试');
    } finally {
      if (mounted && identical(_active, token)) setState(() => _active = null);
    }
  }

  void _choose() {
    final result = _result;
    if (result == null || _selected.isEmpty || !widget.allowed()) return;
    final sources = [
      for (final hit in result.hits)
        if (_selected.contains(hit.source.number)) hit.source,
    ]..sort((a, b) => a.number.compareTo(b.number));
    try {
      Navigator.pop(
        context,
        BookQuestionScope.retrieved(
          sources,
          through: _through!,
          entireBook: _entireBook,
          unit: widget.unit,
        ),
      );
    } on FormatException catch (error) {
      setState(() => _message = error.message);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('检索正文问答')),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                  children: [
                    ..._searchFields(),
                    if (_message case final message?) Text(message),
                    if (_result case final result?) ..._results(result),
                  ],
                ),
              ),
              if (_result?.hits.isNotEmpty == true)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                  child: FilledButton(
                    onPressed: _selected.isEmpty ? null : _choose,
                    child: Text(
                      '核对问答范围（已选 ${_selected.length} ${widget.unit.measure}）',
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );

  List<Widget> _searchFields() => [
    Wrap(
      spacing: 8,
      children: [
        ChoiceChip(
          label: const Text('已读范围'),
          selected: !_entireBook,
          onSelected: (_) => _scope(false),
        ),
        ChoiceChip(
          label: const Text('整本离线'),
          selected: _entireBook,
          onSelected: (_) => _scope(true),
        ),
      ],
    ),
    if (!_entireBook)
      TextField(
        controller: _lastRead,
        keyboardType: TextInputType.number,
        inputFormatters: [FilteringTextInputFormatter.digitsOnly],
        decoration: InputDecoration(
          labelText: '最后读完的${widget.unit.numberLabel}',
          hintText: '1–${widget.chapterCount}',
        ),
        onChanged: (_) => setState(_clearResults),
      )
    else
      const Text('整本离线检索可能包含尚未读到的情节。'),
    TextField(
      controller: _keywords,
      maxLength: BookQuestionSearch.maxKeywordsLength,
      decoration: const InputDecoration(
        labelText: '检索关键词',
        hintText: '用空格分隔人名、地点或事件',
      ),
      onChanged: (_) => setState(_clearResults),
      onSubmitted: (_) => _search(),
    ),
    Align(
      alignment: Alignment.centerLeft,
      child: _active == null
          ? FilledButton.tonal(
              onPressed: _canSearch ? _search : null,
              child: const Text('检索离线正文'),
            )
          : TextButton(
              onPressed: () => setState(_clearResults),
              child: const Text('取消检索'),
            ),
    ),
    if (_active != null) ...[
      const SizedBox(height: 8),
      LinearProgressIndicator(
        value: _eligible == 0 ? null : _checked / _eligible,
      ),
      Text(
        _eligible == 0
            ? '正在核对离线${widget.unit.label}'
            : '已检索 $_checked / $_eligible 个候选${widget.unit.label}',
      ),
    ],
  ];

  List<Widget> _results(BookQuestionSearchResult result) => [
    const SizedBox(height: 10),
    Text(
      '可检索 ${result.readable} / $_through ${widget.unit.measure} · '
      '命中 ${result.matched} ${widget.unit.measure}',
    ),
    if (result.hits.isEmpty)
      Text(
        result.eligible == 0
            ? '范围内没有具备来源记录的离线正文'
            : result.readable == 0
            ? '范围内没有可用于问答的文字'
            : '当前关键词没有可用的正文命中',
      )
    else ...[
      Text(
        '显示 ${result.hits.length} ${widget.unit.measure}，可勾选最多 '
        '${BookQuestionScope.maxChapters} ${widget.unit.measure}。',
      ),
      for (final hit in result.hits) _hit(hit),
    ],
  ];

  Widget _hit(BookQuestionSearchHit hit) {
    final number = hit.source.number;
    final selected = _selected.contains(number);
    return CheckboxListTile(
      title: Text(
        widget.unit == BookQuestionUnit.page
            ? '第 $number 页'
            : '第 $number 章 · ${hit.source.title}',
      ),
      subtitle: Text(hit.preview, maxLines: 3, overflow: TextOverflow.ellipsis),
      value: selected,
      onChanged: !selected && _selected.length >= BookQuestionScope.maxChapters
          ? null
          : (checked) => setState(() {
              if (checked == true) {
                _selected.add(number);
              } else {
                _selected.remove(number);
              }
            }),
    );
  }
}

part of 'book_chapter_version_dialog.dart';

Future<BookWorkOutlineScope?> chooseBookWorkOutlineScope(
  BuildContext context, {
  required BookWorkReading reading,
  required int currentChapter,
  required bool Function() allowed,
  required Listenable changes,
}) => showDialog<BookWorkOutlineScope>(
  context: context,
  builder: (_) => _versionAccess(
    allowed,
    changes,
    _WorkOutlineScopeDialog(reading, currentChapter, allowed, changes),
  ),
);

final class _WorkOutlineScopeDialog extends StatefulWidget {
  const _WorkOutlineScopeDialog(
    this.reading,
    this.currentChapter,
    this.allowed,
    this.changes,
  );

  final BookWorkReading reading;
  final int currentChapter;
  final bool Function() allowed;
  final Listenable changes;

  @override
  State<_WorkOutlineScopeDialog> createState() =>
      _WorkOutlineScopeDialogState();
}

final class _WorkOutlineScopeDialogState
    extends State<_WorkOutlineScopeDialog> {
  late final _first = TextEditingController(text: '${widget.currentChapter}');
  late final _last = TextEditingController(text: '${widget.currentChapter}');
  final _facts = TextEditingController();
  final _direction = TextEditingController();
  List<int> _adopted = const [];
  String? _error;

  int? _number(TextEditingController field) => int.tryParse(field.text.trim());

  void _changeFirst() => setState(() {
    final first = _number(_first);
    if (first != null) {
      _adopted = _adopted.where((number) => number < first).toList();
    }
    _error = null;
  });

  void _confirm() {
    if (!widget.allowed()) return;
    final first = _number(_first) ?? 0;
    final scope = BookWorkOutlineScope(
      first: first,
      last: _number(_last) ?? 0,
      factsFrom: _facts.text.trim().isEmpty ? first : _number(_facts) ?? 0,
      direction: _direction.text,
      adoptedChapters: _adopted,
    );
    try {
      scope.validate(widget.reading.chapters.length);
      for (var number = scope.first; number <= scope.last; number++) {
        if (!widget.reading.canOpen(widget.reading.chapters[number - 1])) {
          throw FormatException('第 $number 章缺少可用的离线正文');
        }
      }
      Navigator.pop(context, scope);
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  @override
  void dispose() {
    for (final field in [_first, _last, _facts, _direction]) {
      field.dispose();
    }
    super.dispose();
  }

  Widget _chapterField(
    TextEditingController field,
    String label, {
    ValueChanged<String>? onChanged,
  }) => TextField(
    controller: field,
    keyboardType: TextInputType.number,
    decoration: InputDecoration(labelText: label),
    onChanged: onChanged,
  );

  List<Widget> _fields() => [
    const Text('请选择 1–12 个离线章节。长章只取开头和结尾片段，设定查阅截至所选结束章。'),
    Row(
      children: [
        Expanded(
          child: _chapterField(
            _first,
            '提纲起始章',
            onChanged: (_) => _changeFirst(),
          ),
        ),
        const SizedBox(width: 16),
        Expanded(child: _chapterField(_last, '提纲结束章')),
      ],
    ),
    _chapterField(_facts, '查阅设定起始章（可选）'),
    if (_number(_first) case final first?
        when first > 1 && first <= widget.reading.chapters.length)
      BookRewriteAdoptedChapters(
        reading: widget.reading,
        through: first,
        selected: _adopted,
        onChanged: (numbers) => setState(() => _adopted = numbers),
        allowed: widget.allowed,
        changes: widget.changes,
      ),
    const SizedBox(height: 12),
    TextField(
      controller: _direction,
      minLines: 3,
      maxLines: 6,
      maxLength: BookReadingAssistant.maxInputLength,
      decoration: const InputDecoration(
        labelText: '描述这段情节要怎样发展',
        border: OutlineInputBorder(),
      ),
    ),
    if (_error case final message?) Text(message),
  ];

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('AI 生成阶段提纲'),
    scrollable: true,
    content: SizedBox(
      width: 510,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: _fields(),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _confirm, child: const Text('核对提纲材料')),
    ],
  );
}

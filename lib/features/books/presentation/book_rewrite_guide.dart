import 'package:flutter/foundation.dart';

import '../../../core/network/cancellation_token.dart';
import '../application/book_reading_assistant.dart';
import '../domain/book_work_trial_direction.dart';

enum BookRewriteEnding {
  rejoin('接回原剧情', '保留这段之后的剧情走向。在选区内交代动机和结果，让结尾自然接回原来的情境。'),
  subtle('只调整细节', '只改必要的动作、对话和措辞，保留事件结果、人物关系和叙述视角。'),
  newThread('留下新伏笔', '让选择带来新的可能，在这段结尾留一处伏笔，暂不揭晓后续。');

  const BookRewriteEnding(this.label, this.instruction);

  final String label, instruction;
}

/// Reading for suggestions and writing prose are distinct, user-initiated
/// operations. Only the selected direction is included in the writing request.
final class BookRewriteGuide extends ChangeNotifier {
  List<BookWorkTrialDirection> _options = const [];
  BookWorkTrialDirection? _selected;
  BookRewriteEnding? _ending;
  CancellationToken? _pending;
  String? _error;

  List<BookWorkTrialDirection> get options => _options;
  BookWorkTrialDirection? get selected => _selected;
  BookRewriteEnding? get ending => _ending;
  String? get error => _error;
  bool get busy => _pending != null;
  bool get hasChoices => _selected != null || _ending != null;

  String compose(String input) => [
    if (input.trim().isNotEmpty) input.trim(),
    if (_selected case final selected?) selected.direction,
    if (_ending case final ending?) ending.instruction,
  ].join('\n');

  String question(String input) {
    const prompt =
        '先读正文，找出可以改变的具体情节或人物动机。每个标题用一个简短的问题征求我的选择，说明改动后会怎样，其中一个方案尽量接回原剧情。';
    final intent = compose(input);
    if (intent.isEmpty) return prompt;
    final question = '$prompt\n我的想法是「$intent」';
    return question.length <= BookReadingAssistant.maxInputLength
        ? question
        : intent;
  }

  void choose(BookWorkTrialDirection option) {
    if (busy || !_options.contains(option)) return;
    _selected = _selected == option ? null : option;
    notifyListeners();
  }

  void chooseEnding(BookRewriteEnding value) {
    if (busy) return;
    _ending = _ending == value ? null : value;
    notifyListeners();
  }

  void reset() {
    _cancel();
    _options = const [];
    _selected = null;
    _ending = null;
    _error = null;
    notifyListeners();
  }

  Future<void> suggest(
    Future<List<BookWorkTrialDirection>?> Function(CancellationToken) read,
  ) async {
    if (busy) return;
    final token = _pending = CancellationToken();
    _error = null;
    notifyListeners();
    try {
      final options = await read(token);
      if (token.isCancelled || options == null) return;
      _options = options;
      _selected = null;
    } on RequestCancelled {
      return;
    } on FormatException catch (error) {
      if (!token.isCancelled) _error = error.message;
    } on Exception {
      if (!token.isCancelled) _error = '这次没能读完。可以重试，也可以直接填写改写要求。';
    } finally {
      if (_pending == token) {
        _pending = null;
        notifyListeners();
      }
    }
  }

  void cancel() {
    _cancel();
    notifyListeners();
  }

  void _cancel() {
    _pending?.cancel();
    _pending = null;
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }
}

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_prompt_template.dart';
import 'package:zero_player/features/books/domain/book_work_trial_direction.dart';

const _stop = {
  'title': '先停船',
  'impact': '守门人获得核对旗号的时间。',
  'direction': '保留信使视角，先放慢船速，再核对旗号。',
};
const _signal = {
  'title': '补一个灯号😊',
  'impact': '同伴看到补发的灯号。',
  'direction': '让信使补发灯号，保持原有旗号规则。',
};

void main() {
  test('directions keep candidate order and the selected instruction', () {
    final options = BookWorkTrialDirection.decode(jsonEncode([_stop, _signal]));
    expect(options.map((option) => option.title), ['先停船', '补一个灯号😊']);
    expect(options.last.impact, _signal['impact']);
    expect(options.last.direction, _signal['direction']);
  });

  test(
    'directions reject malformed, duplicate and out-of-range candidates',
    () {
      final examples = [
        '[{',
        jsonEncode([_stop]),
        jsonEncode([_stop, _signal, _stop, _signal]),
        jsonEncode([
          _stop,
          {..._signal, 'title': '先 停 船'},
        ]),
        jsonEncode([
          _stop,
          {..._signal, 'direction': _stop['direction']},
        ]),
        jsonEncode([
          _stop,
          {..._signal, 'scope': '整本'},
        ]),
        jsonEncode([
          _stop,
          {..._signal, 'direction': '大' * 221},
        ]),
        jsonEncode([
          _stop,
          {..._signal, 'direction': '第一行\n第二行'},
        ]),
        jsonEncode([
          _stop,
          {..._signal, 'direction': ' '},
        ]),
        jsonEncode([
          _stop,
          {..._signal, 'impact': 2},
        ]),
        jsonEncode([
          _stop,
          {..._signal, 'title': String.fromCharCode(0xd800)},
        ]),
      ];
      for (final response in examples) {
        expect(
          () => BookWorkTrialDirection.decode(response),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'the direction response contract survives a full template replacement',
    () {
      const purpose = BookAssistantPurpose.creativeDirections;
      final template = BookPromptTemplate(
        purpose: purpose,
        name: '更换方向提示词',
        placement: BookPromptPlacement.replace,
        instructions: '请参考{{正文}}。偏好：{{输入}}。',
      );
      final prompt = BookPromptTemplate.render(
        purpose: purpose,
        quote: '信使到达码头',
        input: '保持简洁',
        template: template,
      );
      expect(prompt, startsWith('请参考信使到达码头。偏好：保持简洁。'));
      expect(prompt, endsWith(BookWorkTrialDirection.outputContract));
    },
  );
}

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/diagnostics/local_error_log.dart';

void main() {
  test(
    'runtime diagnostics omit private payloads and discard unsafe prior fields',
    () async {
      final root = await Directory.systemTemp.createTemp('zero-runtime-log-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/runtime-errors.json');
      const sample = 'private-book-text and model-key-fixture';
      const frame =
          'package:zero_player/core/diagnostics/local_error_log.dart:32:2';
      await file.writeAsString(
        jsonEncode([
          {
            'time': 1,
            'origin': sample,
            'type': 'FormatException',
            'frames': [
              frame,
              'https://fixture.invalid/$sample',
              '$frame $sample',
            ],
            'error': sample,
            'title': sample,
          },
          {'message': sample},
        ]),
      );
      LocalErrorLog.attach(file);
      LocalErrorLog.record(
        'dart',
        FormatException(sample),
        StackTrace.fromString('#0 failure ($frame)\n$sample'),
      );
      final report = LocalErrorLog.report();
      final records = jsonDecode(report) as List;
      expect(report, isNot(contains(sample)));
      expect(await file.readAsString(), isNot(contains(sample)));
      expect(records, hasLength(2));
      expect(records.first, {
        'time': 1,
        'origin': 'other',
        'type': 'FormatException',
        'frames': [frame],
      });
      expect(records.last['origin'], 'dart');
      expect(records.last['frames'], [frame]);
    },
  );
}

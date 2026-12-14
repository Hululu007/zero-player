import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

import '../test/books/book_work_performance_test.dart'
    show measureProductionBookBranches;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const measure = bool.fromEnvironment('RUN_BOOK_WORK_PERFORMANCE');
  test(
    'Android measures production branch storage, warm reads, and archive recovery',
    () async {
      final cache = await getTemporaryDirectory();
      await measureProductionBookBranches(
        cache,
        downloadedFixture: File('${cache.path}/zp-work-benchmark.sqlite'),
      );
    },
    skip: !Platform.isAndroid || !measure,
    timeout: const Timeout(Duration(minutes: 20)),
  );
}

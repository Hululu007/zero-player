import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/books/book_read_along_test.dart' show verifyReadAlong;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('本地分支阅读时识别后续冲突并采用局部改写', (tester) async {
    for (var i = 0; i < 60; i++) {
      if (tester.binding.lifecycleState == AppLifecycleState.resumed) break;
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
    await verifyReadAlong(tester);
  });
}

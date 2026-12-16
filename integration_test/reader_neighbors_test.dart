import 'package:integration_test/integration_test.dart';

import '../test/books/reader_neighbors_test.dart' as neighbors;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  neighbors.main();
}

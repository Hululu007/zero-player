import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/publications/data/publication_search_text.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the simplified/traditional fold table loads every published pair', () async {
    final fold = await publicationHanFold();
    // The asset ships 4105 pairs. A CRLF checkout used to parse to zero
    // entries, which silently disabled Chinese search on Windows builds.
    expect(fold, isNotEmpty);
    expect(fold[0x8AD6], 0x8BBA, reason: '論 -> 论');
    expect(fold[0x8A9E], 0x8BED, reason: '語 -> 语');
    expect(fold[0x525B], 0x521A, reason: '剛 -> 刚');
    expect(fold[0x7D93], 0x7ECF, reason: '經 -> 经');
    expect(fold[0x7F85], 0x7F57, reason: '羅 -> 罗');
    expect(fold, hasLength(4105));
  });
}

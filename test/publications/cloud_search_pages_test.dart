import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/publications/application/cloud_search_pages.dart';
import 'package:zero_player/features/publications/data/cloud_resource_search.dart';

void main() {
  test('HaiSou retries page three, new searches start from page one', () async {
    final pages = CloudSearchPages();
    final calls = <int>[];
    Future<void> load(CloudSearchPages pager) async {
      await pager.haiSou((page) async {
        calls.add(page);
        if (calls.length == 3) throw const FormatException();
        return (rows: <CloudSearchHit>[], more: page < 3);
      }, () => true);
    }

    await load(pages);
    await load(pages);
    await expectLater(load(pages), throwsFormatException);
    expect(pages.hasHaiSou, isTrue);
    await load(pages);
    expect(pages.hasHaiSou, isFalse);
    expect(calls, [1, 2, 3, 3]);
    await load(CloudSearchPages());
    expect(calls.last, 1);
  });
  test(
    'PanHub retries the last successful cursor after a failed stream',
    () async {
      final pages = CloudSearchPages();
      final calls = <PanHubCursor?>[];
      final cursor = (total: 18, completed: {2, 3});
      Future<void> load() async {
        await pages.panHub((previous, advance) async {
          calls.add(previous);
          advance(previous == null ? cursor : null);
          if (calls.length == 2) throw const FormatException();
          return [];
        }, () => true);
      }

      await load();
      await expectLater(load(), throwsFormatException);
      expect(pages.hasPanHub, isTrue);
      await load();
      expect(pages.hasPanHub, isFalse);
      expect(calls, [null, cursor, cursor]);
    },
  );
}

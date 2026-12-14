import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/features/books/data/local_book.dart';
import 'package:zero_player/features/books/data/local_book_picker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'streams an unknown-length document and removes staging after use',
    _readUnknownSize,
  );
  test(
    'rejects an oversized original before opening its stream',
    _rejectOversized,
  );
  test(
    'rejects a known size with inadequate cache capacity before reading',
    _rejectBeforeReading,
  );
  test(
    'discards a partially staged unknown-length document that exceeds capacity',
    _rejectWhileReading,
  );
  test(
    'discards a partial file when a read returns after cancellation',
    _cancelDuringRead,
  );
}

Future<void> _readUnknownSize() async {
  final fixture = await _PickerFixture.create();
  final blocks = [
    Uint8List.fromList([7, 9]),
    Uint8List.fromList([3]),
    Uint8List(0),
  ].iterator;
  fixture.document(
    size: null,
    read: () => blocks.moveNext() ? blocks.current : null,
  );
  final result = await fixture.picker.read(CancellationToken(), (file) async {
    expect(p.basename(file.path), 'SafLanding.TXT');
    expect(fixture.calls.last.method, 'release');
    return file.readAsBytes();
  }, originalFormat: 'txt');
  expect(result, [7, 9, 3]);
  expect(fixture.calls.first.arguments, containsPair('local', true));
  expect(fixture.calls.first.arguments, containsPair('originalFormat', 'txt'));
  expect(fixture.root.listSync(), isEmpty);
}

Future<void> _rejectOversized() async {
  final fixture = await _PickerFixture.create();
  fixture.document(size: maxLocalBookBytes + 1);
  await expectLater(
    fixture.picker.read(
      CancellationToken(),
      (_) async => fail('selected oversized file'),
    ),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('128 MiB'),
      ),
    ),
  );
  expect(fixture.calls.map((call) => call.method), ['choose', 'release']);
  expect(fixture.root.listSync(), isEmpty);
}

Future<void> _rejectBeforeReading() async {
  final fixture = await _PickerFixture.create();
  fixture.document(size: 10, available: 9);
  await expectLater(
    fixture.picker.read(
      CancellationToken(),
      (_) async => fail('selected over-budget file'),
    ),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('可用空间不足'),
      ),
    ),
  );
  expect(fixture.calls.map((call) => call.method), [
    'choose',
    'cacheAvailableBytes',
    'release',
  ]);
  expect(fixture.root.listSync(), isEmpty);
}

Future<void> _rejectWhileReading() async {
  final fixture = await _PickerFixture.create();
  var index = 0;
  fixture.document(
    size: null,
    available: 3,
    read: () => Uint8List.fromList([++index, 0]),
  );
  await expectLater(
    fixture.picker.read(
      CancellationToken(),
      (_) async => fail('used a partial file'),
    ),
    throwsA(
      isA<FormatException>().having(
        (error) => error.message,
        'message',
        contains('可用空间不足'),
      ),
    ),
  );
  expect(index, 2);
  expect(fixture.calls.last.method, 'release');
  expect(fixture.root.listSync(), isEmpty);
}

Future<void> _cancelDuringRead() async {
  final fixture = await _PickerFixture.create();
  final secondRead = Completer<void>();
  final response = Completer<Uint8List>();
  var reads = 0;
  fixture.document(
    size: 4,
    read: () {
      if (++reads == 1) return Uint8List.fromList([1, 2]);
      secondRead.complete();
      return response.future;
    },
  );
  final token = CancellationToken();
  final import = fixture.picker.read(
    token,
    (_) async => fail('used a cancelled file'),
  );
  final cancelled = expectLater(import, throwsA(isA<RequestCancelled>()));
  await secondRead.future;
  token.cancel();
  response.complete(Uint8List.fromList([3, 4]));
  await cancelled;
  expect(fixture.calls.last.method, 'release');
  expect(fixture.root.listSync(), isEmpty);
}

final class _PickerFixture {
  _PickerFixture(this.root)
    : picker = LocalBookPicker(
        android: true,
        temporaryDirectory: () async => root,
      );

  static const _channel = MethodChannel('zero_player/publications_files');
  static final _messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final Directory root;
  final LocalBookPicker picker;
  final calls = <MethodCall>[];

  static Future<_PickerFixture> create() async {
    final root = await Directory.systemTemp.createTemp(
      'zero-test-book-import-',
    );
    addTearDown(() async {
      _messenger.setMockMethodCallHandler(_channel, null);
      await root.delete(recursive: true);
    });
    return _PickerFixture(root);
  }

  void document({
    required int? size,
    int available = 1024,
    FutureOr<Uint8List?> Function()? read,
  }) {
    _messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'choose' => {'name': 'folder\\SafLanding.TXT', 'size': size},
        'cacheAvailableBytes' => available,
        'read' =>
          read == null ? throw StateError('Unexpected read') : await read(),
        'release' => null,
        _ => throw StateError('Unexpected method ${call.method}'),
      };
    });
  }
}

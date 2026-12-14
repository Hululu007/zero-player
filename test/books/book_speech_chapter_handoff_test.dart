import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/application/reader_offline_speech.dart';
import 'package:zero_player/features/books/data/books_repository.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/presentation/book_reader_page.dart';
import 'package:zero_player/features/books/presentation/book_vault_gate.dart';
import 'package:zero_player/features/books/presentation/reader_pagination.dart';

import '../../test_support/book_fixture_source.dart';
import '../../test_support/mobile_app_fixture.dart';

const _channel = MethodChannel('zero_player/platform');
const _first = 'The first chapter is ready.';
const _second = 'The second chapter should wait.';
const _password = 'chapter-handoff-fixture';

void main() {
  testWidgets(
    'locking the private shelf during chapter handoff drops the next utterance',
    _lockDuringHandoff,
    skip: !Platform.isWindows,
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );
}

Future<void> _lockDuringHandoff(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  final (book, chapters) = (await tester.runAsync(() async {
    await fixture.initialize();
    return _privateNovel(
      fixture.services.books,
    ).timeout(const Duration(seconds: 12));
  }))!;
  final services = fixture.services;
  final vault = services.books.store.vault;
  final release = Completer<void>();
  final spoken = <String>[];
  var stopped = false;
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    switch (call.method) {
      case 'offlineSpeechInventory':
        return {
          'status': 'available',
          'voices': [
            {'id': 'en', 'name': 'Installed', 'language': 'en-US'},
          ],
        };
      case 'offlineSpeechSpeak':
        spoken.add((call.arguments as Map)['text'] as String);
        return true;
      case 'offlineSpeechStatus':
        return 'speaking';
      case 'offlineSpeechStop':
        stopped = true;
        await release.future;
        return null;
      default:
        return null;
    }
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  try {
    await tester.pumpWidget(
      MaterialApp(
        home: BookVaultGate(
          store: services.books.store,
          bookId: book.id,
          builder: (_) => BookReaderPage(
            repository: services.books,
            book: book,
            chapters: chapters,
            initial: chapters.first,
          ),
        ),
      ),
    );
    Future<void> tap(String label) async {
      final target = find.byTooltip(label).hitTestable();
      await fixture.waitFor(tester, () => target.evaluate().isNotEmpty);
      await tester.tap(target);
      await tester.pump();
    }

    await tap('阅读菜单');
    await tester.longPress(find.byTooltip('从当前位置朗读'));
    await tester.pumpAndSettle();
    expect(find.text('朗读设置'), findsOneWidget);
    expect(spoken, isEmpty);
    await tester.tap(find.text('15 分钟'));
    await tester.tap(find.text('跟随朗读翻页'));
    await tester.pump();
    await tester.tap(find.text('开始朗读'));
    await tester.pumpAndSettle();
    await fixture.waitFor(tester, () => spoken.isNotEmpty);
    expect(services.readerSpeech.follow, isFalse);
    expect(services.readerSpeech.stopAt, isNotNull);
    expect(spoken, [_first]);
    await tap('朗读下一章');
    await fixture.waitFor(tester, () => stopped);
    expect(spoken, [_first]);
    vault.lock();
    await tester.pump();
    expect(find.text('私密内容已锁定'), findsOneWidget);
    expect(find.byType(ReaderViewport), findsNothing);
    bool? unlocked;
    await tester.runAsync(() async {
      unawaited(
        vault.unlock(_password).then<void>((value) => unlocked = value),
      );
    });
    await fixture.waitFor(tester, () => unlocked != null);
    expect(unlocked, isTrue);
    release.complete();
    final viewport = find.byType(ReaderViewport);
    await fixture.waitFor(tester, () => viewport.evaluate().isNotEmpty);
    await fixture.settle(tester);
    expect(tester.widget<ReaderViewport>(viewport).text, contains(_first));
    expect(services.readerSpeech.status, ReaderSpeechStatus.idle);
    expect(spoken, [_first]);
  } finally {
    if (!release.isCompleted) release.complete();
    vault.lock();
    await fixture.finish(tester);
  }
}

Future<(Book, List<BookChapter>)> _privateNovel(BooksRepository books) async {
  final source = bookFixtureSource('speech-handoff.example');
  final book = Book(
    source.id,
    BookKind.text,
    '私密朗读测试',
    '测试作者',
    source.endpoint.resolve('/book'),
  );
  final chapters = [
    BookChapter('第一章', source.endpoint.resolve('/one')),
    BookChapter('第二章', source.endpoint.resolve('/two')),
  ];
  await books.importSources([source]);
  await books.saveSource(source, {'enabled': true});
  await books.store.saveBook(book, chapters: chapters, favorite: true);
  for (final (index, body) in const [_first, _second].indexed) {
    final chapter = chapters[index];
    final evidence = await books.downloadGuard.capture(
      book,
      chapter,
      book,
      chapter,
    );
    final lease = books.downloadGuard.lease();
    await books.store.saveProvenText(
      book,
      chapter,
      '${chapter.title}\n\n$body',
      evidence,
      () => books.downloadGuard.validate(evidence, expected: lease),
    );
  }
  await books.store.vault.create(_password);
  await books.store.moveToVault(book);
  return (book, chapters);
}

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/aoaostar_book_catalog.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/books_repository.dart';
import 'package:zero_player/features/books/data/legado/legado_browser.dart';
import 'package:zero_player/features/books/data/legado/legado_import.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/legado_source_fingerprint.dart';
import 'package:zero_player/features/books/presentation/legado_browser.dart';

import '../../test_support/verified_temp_directory.dart';

BookSource _book(String login) => parseBookSourceRecord({
  'bookSourceName': '交互书源',
  'bookSourceUrl': 'https://site.fixture.example',
  'searchUrl': '/s?q={{key}}',
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'ruleContent': {
    'content': "@js:java.startBrowserAwait(baseUrl,'title').body()",
  },
  'loginUrl': login,
});

void main() {
  final source = _book('/login');
  final target = Uri.https('site.fixture.example', '/login');
  test(
    'only same-site public pages survive import and source review changes',
    () {
      expect(source.legadoLoginPage, target);
      expect(
        _book('http://site.fixture.example/login').legadoLoginPage,
        target,
      );
      expect(
        BookSource.fromJson(
          jsonDecode(jsonEncode(source.toJson())),
        ).legadoLoginPage,
        target,
      );
      final feed = importLegadoFeed({
        'sourceName': '订阅',
        'sourceUrl': 'https://site.fixture.example/rss',
        'loginUrl': '/login',
      });
      expect(feed.legadoLoginPage, target);
      expect(bookScriptApprovalKey(source), startsWith('browser-v1:'));
      final changed = _book('/login.php');
      expect(
        bookScriptApprovalKey(source),
        isNot(bookScriptApprovalKey(changed)),
      );
      expect(
        legadoSourceFingerprint(source.legado!),
        legadoSourceFingerprint(changed.legado!),
      );
      for (final address in [
        'https://other.example/login',
        '//site.fixture.example/login',
        'https://user@site.fixture.example',
        'https://site.fixture.example:81',
        'javascript:login()',
        'function login(){}',
        '/login?token=private',
        '/login?next=other',
        '/login#secret',
        '/login,{}',
        '/login%0a',
        '/login%5C',
        '/login?%70assword=x',
        '/login?word=a&word=b',
      ]) {
        final unsafe = _book(address);
        expect(unsafe.legadoLoginPage, isNull, reason: address);
        expect(unsafe.legado!.toJson(), isNot(contains('loginPage')));
        expect(unsafe.legado!.requiresLogin, isTrue);
      }
    },
  );

  test(
    'browser permission is limited to one foreground source and operation',
    () async {
      final token = CancellationToken();
      LegadoPagePrompt? latePrompt;
      var calls = 0;
      Future<bool> prompt(
        BookSource s,
        Uri url,
        bool again,
        CancellationToken t,
      ) async {
        calls++;
        return true;
      }

      await withLegadoBrowser(source.id, prompt, () async {
        final handler = foregroundLegadoPrompt!;
        expect(await handler(source, target, true, token), isTrue);
        expect(await handler(source, target, true, token), isFalse);
      });
      await withLegadoBrowser('other', prompt, () async {
        expect(
          await foregroundLegadoPrompt!(source, target, true, token),
          isFalse,
        );
      });
      await withLegadoBrowser(source.id, prompt, () async {
        latePrompt = foregroundLegadoPrompt;
      });
      expect(await latePrompt!(source, target, true, token), isFalse);
      expect(foregroundLegadoPrompt, isNull);
      expect(calls, 1);
    },
  );

  testWidgets(
    'browser confirmation, return, cancellation and source revocation',
    (tester) async {
      final root = (await tester.runAsync(
        () => VerifiedTempDirectory.create('book-browser-'),
      ))!;
      final services = AppServices.scoped(root.directory, AppDatabase.memory());
      addTearDown(() async {
        await tester.runAsync(() async {
          await services.close();
          await root.delete();
        });
      });
      await services.settings.load();
      await services.supervision.load();
      final repo = services.books;
      final catalog = await AoaoStarBookCatalog.load();
      final filter = services.contentPolicy.filterAdult ? 'filtered' : 'all';
      await repo.store.write(
        'books_catalog_revision',
        '${catalog.revision}:adult-$filter:2',
      );
      await repo.importSources([source]);
      final entry = (await repo.sourceEntry(BookKind.text, source.id))!;
      expect(repo.canOpenLegadoPage(source, target, login: true), isFalse);
      await repo.setSourcesEnabled(
        BookKind.text,
        {source.id},
        true,
        reviewed: [entry],
      );
      expect(repo.canOpenLegadoPage(source, target), isTrue);
      expect(
        repo.canOpenLegadoPage(source, target.resolve('/other'), login: true),
        isFalse,
      );
      final opened = <Uri>[];
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('source'))),
      );
      final context = tester.element(find.text('source'));
      Future<bool> show(CancellationToken token, {bool login = false}) =>
          confirmBookPage(
            context,
            repo,
            source,
            target,
            token,
            login: login,
            refetch: !login,
            launch: (uri) async {
              opened.add(uri);
              return true;
            },
          );
      Future<void> tap(String label) async {
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      var result = show(CancellationToken());
      await tap('取消');
      expect(await result, isFalse);
      expect(opened, isEmpty);
      result = show(CancellationToken());
      await tap('打开网页');
      expect(opened, [target]);
      await tap('已完成，重新读取');
      expect(await result, isTrue);
      result = show(CancellationToken(), login: true);
      await tap('打开网页');
      expect(await result, isTrue);
      final token = CancellationToken();
      result = show(token);
      await tester.pumpAndSettle();
      token.cancel();
      await tester.pumpAndSettle();
      expect(await result, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
      result = show(CancellationToken());
      await tester.pumpAndSettle();
      await repo.setSourcesEnabled(BookKind.text, {source.id}, false);
      await tap('打开网页');
      expect(await result, isFalse);
      expect(opened, [target, target]);
    },
  );
}

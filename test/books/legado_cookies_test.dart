import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/app/app_services.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/aoaostar_book_catalog.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/legado/legado_cookies.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/legado_source_fingerprint.dart';
import 'package:zero_player/features/books/presentation/book_sources_page.dart';

BookSource _source({bool hint = true}) => parseBookSourceRecord({
  'bookSourceName': 'Cookie 页面回放',
  'bookSourceUrl': 'https://reading-books.example/',
  'enabledCookieJar': hint,
  'searchUrl': '/s,{"method":"POST","body":"q={{key}}"}',
  'approvedSearchRedirect': true,
  'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
  'approvedReadingQueries': true,
  'ruleContent': {
    'content':
        r'''@js:java.ajax('/api/reader_js.php,{"method":"POST","body":"bid=7"}')''',
  },
});

void main() {
  final origin = Uri.parse('https://books.example/');
  test(
    'cookie declaration survives imports without changing historical rule identity',
    () {
      final on = _source();
      final off = _source(hint: false);
      expect(on.id, off.id);
      expect(on.supportsLegadoCookies, isTrue);
      expect(BookSource.fromJson(on.toJson()).legado!.enabledCookieJar, isTrue);
      expect(
        legadoSourceFingerprint(on.legado!),
        legadoSourceFingerprint(off.legado!),
      );
      expect(off.legado!.toJson(), isNot(contains('enabledCookieJar')));
    },
  );
  test(
    'cookies are scoped to HTTPS, exact host, port and path, longest path first',
    () {
      final jar = LegadoCookieJar(origin).request(() => true);
      final uri = origin.resolve('/title/intro');
      jar.receive(uri, [
        'theme=default; Path=/; Secure; HttpOnly; SameSite=Lax',
        'theme=paper',
        'lang=cn; Domain=.books.example; Path=/title',
        'lang=other; Domain=example; Path=/',
        'bad=value; Domain=other.example',
        'bad name=invalid',
        'x=one\nheader:two',
        '__Host-wrong=1; Secure; Domain=books.example; Path=/',
        '__Secure-wrong=2; Path=/',
      ]);
      expect(jar.header(uri), 'theme=paper; lang=cn; theme=default');
      expect(
        jar.header(origin.resolve('/title')),
        'theme=paper; lang=cn; theme=default',
      );
      expect(jar.header(origin.resolve('/title2')), 'theme=default');
      for (final other in [
        uri.replace(host: 'm.books.example'),
        uri.replace(port: 444),
        uri.replace(userInfo: 'not-allowed'),
        uri.replace(scheme: 'http'),
      ]) {
        expect(jar.header(other), isEmpty);
        jar.receive(other, ['theme=other; Path=/']);
      }
      expect(jar.header(origin), 'theme=default');
      expect(
        () => LegadoCookieJar(origin.replace(scheme: 'http')),
        throwsFormatException,
      );
    },
  );
  test(
    'expiration, deletion, replacement, limits and reset ignore late writes',
    () {
      var now = DateTime.utc(2026);
      final memory = LegadoCookieJar(origin, clock: () => now);
      final jar = memory.request(() => true);
      jar.receive(origin, [
        'a=one; Max-Age=30; Expires=Wed, 09 Jun 2021 10:18:14 GMT',
        'b=two; Expires=Wed, 09 Jun 2021 10:18:14 GMT',
        'c=three; Max-Age=999999',
        'd=four',
        'long=${'x' * 4100}',
      ]);
      expect(jar.header(origin), 'a=one; c=three; d=four');
      jar.receive(origin, ['a=next; Max-Age=30', 'd=; Max-Age=0']);
      expect(jar.header(origin), 'a=next; c=three');
      now = now.add(const Duration(seconds: 30));
      expect(jar.header(origin), 'c=three');
      now = now.add(const Duration(hours: 8));
      expect(jar.header(origin), isEmpty);
      jar.receive(origin, [for (var i = 0; i < 60; i++) 'k$i=${'x' * 200}']);
      expect(jar.header(origin).length, lessThanOrEqualTo(8192));
      expect(jar.header(origin), isNot(contains('k0=')));
      memory.clear();
      jar.receive(origin, ['after=stale']);
      expect(memory.request(() => true).header(origin), isEmpty);
      expect(
        () => memory.request(() => false).header(origin),
        throwsA(isA<RequestCancelled>()),
      );
    },
  );
  testWidgets('the source menu asks separately and can revoke the setting', (
    tester,
  ) async {
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('legado-cookie-menu-'),
    ))!;
    final app = AppServices.scoped(root, AppDatabase.memory());
    addTearDown(() async {
      await tester.runAsync(() async {
        await app.close();
        await root.delete(recursive: true);
      });
    });
    await app.settings.load();
    await app.supervision.load();
    final catalog = await AoaoStarBookCatalog.load();
    final filter = app.contentPolicy.filterAdult ? 'filtered' : 'all';
    await app.books.store.write(
      'books_catalog_revision',
      '${catalog.revision}:adult-$filter:2',
    );
    final source = _source();
    await app.books.importSources([source]);
    await app.books.setSourcesEnabled(BookKind.text, {source.id}, true);
    Future<bool> permitted() async =>
        (await app.books.sourceEntry(BookKind.text, source.id))!.siteCookies;
    await tester.pumpWidget(
      MaterialApp(
        home: BookSourcesPage(services: app, kind: BookKind.text),
      ),
    );
    for (var i = 0; i < 35; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 100));
      if (find.byTooltip('来源操作').evaluate().isNotEmpty) break;
    }
    await tester.tap(find.byTooltip('搜索渠道'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, source.name);
    await tester.pumpAndSettle();
    Future<void> open(String text) async {
      await tester.tap(find.byTooltip('来源操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await open('允许临时 Cookie…');
    expect(find.textContaining('该书源声明需要 Cookie'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await permitted(), isFalse);
    await open('允许临时 Cookie…');
    await tester.tap(find.text('允许此书源'));
    await tester.pumpAndSettle();
    expect(await permitted(), isTrue);
    Future<bool> redirect() async =>
        (await app.books.sourceEntry(BookKind.text, source.id))!.searchRedirect;
    expect(await redirect(), isFalse);
    await open('允许搜索结果跳转…');
    await tester.tap(find.text('允许本站跳转'));
    await tester.pumpAndSettle();
    expect(await redirect(), isTrue);
    expect(await permitted(), isTrue);
    Future<bool> queries() async =>
        (await app.books.sourceEntry(BookKind.text, source.id))!.readingQueries;
    expect(await queries(), isFalse);
    await open('允许书目和正文查询…');
    expect(find.textContaining('/api/reader_js.php'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await queries(), isFalse);
    await open('允许书目和正文查询…');
    await tester.tap(find.text('允许本站查询'));
    await tester.pumpAndSettle();
    expect(await queries(), isTrue);
    Future<bool> lookup() async =>
        (await app.books.sourceEntry(BookKind.text, source.id))!.bookLookup;
    expect(await lookup(), isFalse);
    await open('允许找回书籍地址…');
    expect(find.textContaining('404 或 410'), findsOneWidget);
    expect(find.textContaining('可能找错书'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await lookup(), isFalse);
    await open('允许找回书籍地址…');
    await tester.tap(find.text('允许找回地址'));
    await tester.pumpAndSettle();
    expect(await lookup(), isTrue);
    await open('关闭书籍地址找回');
    expect(await lookup(), isFalse);
    await open('关闭并清除临时 Cookie');
    expect(await permitted(), isFalse);
    expect(await redirect(), isTrue);
    await open('关闭搜索结果跳转');
    expect(await redirect(), isFalse);
    expect(await queries(), isTrue);
    await open('关闭书目和正文查询');
    expect(await queries(), isFalse);
    await tester.pumpWidget(const SizedBox());
  });
}

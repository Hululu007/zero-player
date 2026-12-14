import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/application/book_prompt_templates.dart';
import 'package:zero_player/features/books/data/book_store.dart';
import 'package:zero_player/features/books/data/book_vault.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/book_assistant.dart';
import 'package:zero_player/features/books/domain/book_prompt_template.dart';
import 'package:zero_player/features/settings/data/backup_service.dart';
import 'package:zero_player/features/settings/presentation/settings_page.dart';

import '../../test_support/mobile_app_fixture.dart';

const _purpose = BookAssistantPurpose.translation;
final _book = Book(
  'fixture',
  BookKind.text,
  '提示词样书',
  '',
  Uri.https('reader.fixture', '/book'),
);
void _allow() {}

void main() {
  test(
    'template placement and variable expansion preserve the exact input scope',
    () {
      const quote = '原文标记 {{输入}} 🙂';
      const input = '英语';
      String render(BookPromptTemplate? template) => BookPromptTemplate.render(
        purpose: _purpose,
        quote: quote,
        input: input,
        glossary: [(source: '原文标记', translation: 'Marker')],
        template: template,
      );
      final base = render(null);
      expect(base, contains(quote));
      expect(
        render(_version('置前', '先处理语气。', BookPromptPlacement.prepend)),
        '先处理语气。\n\n$base',
      );
      expect(
        render(_version('置后', '保留符号。', BookPromptPlacement.append)),
        '$base\n\n保留符号。',
      );
      final inserted = render(
        _version(
          '术语规则',
          '请保留大小写。',
          BookPromptPlacement.insert,
          BookPromptSection.terms,
        ),
      );
      expect(inserted, contains('原文标记 → Marker\n\n请保留大小写。\n\n使用清楚、简洁的表达。'));
      expect(
        render(_version('替换', '{{正文}} / {{输入}}', BookPromptPlacement.replace)),
        '$quote / $input',
      );
      expect(
        () => _version('未知', '{{读者历史}}', BookPromptPlacement.replace),
        throwsFormatException,
      );
      expect(
        () => BookPromptTemplate.render(
          purpose: _purpose,
          quote: '字' * 10000,
          input: input,
          template: _version(
            '超量',
            '{{正文}}{{正文}}{{正文}}',
            BookPromptPlacement.replace,
          ),
        ),
        throwsFormatException,
      );
    },
  );
  test(
    'book overrides, historical resolution and stale edits remain distinct',
    _checkHistory,
  );
  test(
    'book prompt history moves into encryption and stays outside ordinary backup',
    _checkVault,
  );
  testWidgets(
    'general settings previews and saves a named template without dispatch',
    _checkSettings,
  );
}

BookPromptTemplate _version(
  String name,
  String instructions,
  BookPromptPlacement placement, [
  BookPromptSection? section,
]) => BookPromptTemplate(
  purpose: _purpose,
  name: name,
  placement: placement,
  instructions: instructions,
  section: section,
);

BookStore _store() {
  final store = BookStore(AppDatabase.memory());
  addTearDown(() async {
    store.vault.dispose();
    await store.db.close();
  });
  return store;
}

Future<void> _checkHistory() async {
  final bookStore = _store();
  final shared = BookPromptTemplates.global(bookStore.db);
  final book = BookPromptTemplates.forBook(bookStore, _book);
  final original = _version('默认版一', '第一版指令', BookPromptPlacement.append);
  final later = _version('默认版二', '第二版指令', BookPromptPlacement.prepend);
  final local = _version('本书特有', '限定本书', BookPromptPlacement.replace);
  final empty = await shared.load(_purpose, _allow);
  final first = await shared.save(
    template: original,
    previous: empty,
    check: _allow,
  );
  expect((await book.effective(_purpose, _allow))?.id, original.id);
  await expectLater(
    shared.save(template: later, previous: empty, check: _allow),
    throwsFormatException,
  );
  final second = await shared.save(
    template: later,
    previous: first,
    check: _allow,
  );
  expect(
    (await book.byRevision(_purpose, original.id, _allow))?.instructions,
    original.instructions,
  );
  final state = await book.save(
    template: local,
    previous: await book.load(_purpose, _allow),
    check: _allow,
  );
  expect((await book.effective(_purpose, _allow))?.id, local.id);
  expect(
    (await book.availableVersions(_purpose, _allow)).map((item) => item.id),
    [local.id, later.id, original.id],
  );
  expect(
    (await book.resolve(_purpose, (revision: original.id), _allow))?.id,
    original.id,
  );
  expect(await book.resolve(_purpose, (revision: null), _allow), isNull);
  expect((await book.resolve(_purpose, null, _allow))?.id, local.id);
  expect(
    (await book.byRevision(_purpose, later.id, _allow))?.instructions,
    later.instructions,
  );
  await shared.activate(
    purpose: _purpose,
    previous: second,
    id: original.id,
    check: _allow,
  );
  await book.activate(
    purpose: _purpose,
    previous: state,
    id: null,
    check: _allow,
  );
  expect((await book.effective(_purpose, _allow))?.id, original.id);
  expect((await book.byRevision(_purpose, local.id, _allow))?.id, local.id);
  expect(await book.byRevision(_purpose, null, _allow), isNull);
}

Future<void> _checkVault() async {
  final store = _store();
  await store.saveBook(_book, favorite: true);
  final templates = BookPromptTemplates.forBook(store, _book);
  final first = _version('保密版一', '私密指令甲 0bc4', BookPromptPlacement.prepend);
  final next = _version('保密版二', '私密指令乙 8cd1', BookPromptPlacement.prepend);
  final empty = await templates.load(_purpose, _allow);
  final saved = await templates.save(
    template: first,
    previous: empty,
    check: _allow,
  );
  var checks = 0;
  await expectLater(
    templates.save(
      template: next,
      previous: saved,
      check: () {
        if (++checks == 5) throw const RequestCancelled();
      },
    ),
    throwsA(isA<RequestCancelled>()),
  );
  expect((await templates.load(_purpose, _allow)).versions.single.id, first.id);
  await templates.save(template: next, previous: saved, check: _allow);
  await store.vault.create('template-fixture-vault');
  await store.moveToVault(_book);
  store.vault.lock();
  final plain = await store.db.rows(
    "SELECT key FROM app_meta WHERE key GLOB 'books_prompt_templates:*'",
  );
  expect(plain, isEmpty);
  final encrypted = await store.db.rows(
    'SELECT value FROM app_meta WHERE key GLOB ?',
    ['${BookVault.dataPrefix}books_prompt_templates:*'],
  );
  expect(encrypted, hasLength(1));
  expect(encrypted.toString(), isNot(contains(first.instructions)));
  expect(
    await BackupService(store.db).export(),
    isNot(contains('books_prompt_templates')),
  );
  await expectLater(
    templates.effective(_purpose, _allow),
    throwsA(isA<VaultLockedException>()),
  );
  expect(await store.vault.unlock('template-fixture-vault'), isTrue);
  expect((await templates.effective(_purpose, _allow))?.id, next.id);
  expect(
    (await templates.byRevision(_purpose, first.id, _allow))?.instructions,
    first.instructions,
  );
}

Future<void> _checkSettings(WidgetTester tester) async {
  final fixture = MobileAppFixture();
  await tester.runAsync(fixture.initialize);
  addTearDown(() => fixture.finish(tester));
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: SettingsPage(services: fixture.services)),
    ),
  );
  await tester.tap(find.widgetWithText(ListTile, '通用'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ListTile, '阅读提示词'));
  await fixture.waitFor(tester, () => find.text('新建版本').evaluate().isNotEmpty);
  await tester.tap(find.text('新建版本'));
  await tester.pumpAndSettle();
  await tester.enterText(find.widgetWithText(TextField, '版本名称'), '清楚版');
  await tester.enterText(
    find.widgetWithText(TextField, '模板指令'),
    '核对 {{输入}} 的格式。',
  );
  await tester.tap(find.text('预览样例'));
  await tester.pumpAndSettle();
  final preview = tester.widgetList<SelectableText>(
    find.byType(SelectableText),
  );
  expect(preview.map((value) => value.data), [
    contains('岑舟'),
    contains('核对 英语 的格式。'),
  ]);
  final templates = BookPromptTemplates.global(fixture.services.db);
  expect(
    await tester.runAsync(() => templates.effective(_purpose, _allow)),
    isNull,
  );
  final save = find.text('保存并启用');
  await tester.ensureVisible(save);
  await tester.tap(save);
  await fixture.waitFor(
    tester,
    () => find.text('已保存提示词设置').evaluate().isNotEmpty,
  );
  final stored = await tester.runAsync(
    () => templates.effective(_purpose, _allow),
  );
  expect(stored?.name, '清楚版');
  expect(stored?.instructions, '核对 {{输入}} 的格式。');
  await tester.tap(find.text('恢复内置模板'));
  await fixture.waitFor(tester, () => find.text('内置模板').evaluate().isNotEmpty);
  expect(
    await tester.runAsync(() => templates.effective(_purpose, _allow)),
    isNull,
  );
  final enable = find.widgetWithText(TextButton, '启用');
  await tester.ensureVisible(enable);
  await tester.tap(enable);
  await fixture.waitFor(tester, () => find.text('已启用').evaluate().isNotEmpty);
  expect(
    (await tester.runAsync(() => templates.effective(_purpose, _allow)))?.id,
    stored?.id,
  );
  expect(tester.takeException(), isNull);
}

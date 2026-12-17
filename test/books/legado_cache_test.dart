import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/core/network/cancellation_token.dart';
import 'package:zero_player/core/persistence/app_database.dart';
import 'package:zero_player/features/books/data/book_download_evidence.dart';
import 'package:zero_player/features/books/data/book_import.dart';
import 'package:zero_player/features/books/data/book_legado_cache.dart';
import 'package:zero_player/features/books/data/book_site_revision.dart';
import 'package:zero_player/features/books/data/legado/legado_cache.dart';
import 'package:zero_player/features/books/domain/book.dart';
import 'package:zero_player/features/books/domain/legado_source.dart';

BookSource _source({String name = '书源', String? code}) =>
    parseBookSourceRecord({
      'bookSourceName': name,
      'bookSourceUrl': 'https://cache.fixture.example/',
      'searchUrl': '/search?q={{key}}',
      'ruleSearch': {'bookList': 'li', 'name': 'a@text', 'bookUrl': 'a@href'},
      'ruleContent': {'content': code ?? "@js:cache.getFile('key')"},
    });

void main() {
  test('discovery choices accept a finite list and refresh-only actions', () {
    const select = {
      'title': '分类',
      'type': 'select',
      'chars': ['甲', '乙', '乙', '\u202e丙'],
      'default': '乙',
      'action': 'java.refreshExplore();',
    };
    final initial = LegadoExploreChoice.parse(select, {'分类': '丙'})!;
    expect(initial.values, ['甲', '乙']);
    expect(initial.selected, '乙');
    expect(LegadoExploreChoice.parse(select, {'分类': '甲'})!.selected, '甲');
    expect(
      LegadoExploreChoice.parse({...select, 'title': 'constructor'}, {}),
      isNull,
    );
    expect(
      LegadoExploreChoice.parse({
        ...select,
        'action': 'java.refreshExplore();run()',
      }, {}),
      isNull,
    );
  });
  test(
    'saved selections have their own namespace and bounded history',
    () async {
      final cache = LegadoCache();
      final frame = await cache.begin();
      frame.invoke('put', ['类别', '存储', 0]);
      expect(
        frame.saveChoices({'类别': '初始', 'save': '覆盖', '__proto__': '覆盖'}),
        isTrue,
      );
      expect(frame.saveChoices({'类别': '初始'}), isFalse);
      expect(frame.info, {'类别': '初始'});
      for (var i = 0; i < 28; i++) {
        frame.saveChoices({...frame.info, '榜$i': '选项'});
      }
      await cache.commit(frame, () {});
      final after = await cache.begin();
      expect(after.info, hasLength(24));
      expect(after.info['榜27'], '选项');
      expect(after.info.containsKey('类别'), isFalse);
      expect(after.invoke('get', ['类别']), '存储');
    },
  );
  test('cache calls need review and property aliases do not grant it', () {
    final state = _source(code: "@js:book.getVariable('custom')");
    expect(state.needsScriptReview, isTrue);
    expect(bookScriptApprovalKey(state), startsWith('book-data-v1:'));
    expect(state.legado!.cautions.join(), contains('自定义简介'));
    final source = _source();
    expect(source.needsScriptReview, isTrue);
    expect(bookScriptApprovalKey(source), startsWith('cache-v1:'));
    expect(
      _source(code: "@js:cache['getFile']('key')").needsScriptReview,
      isFalse,
    );
    expect(source.legado!.cautions.any((s) => s.contains('缓存')), isTrue);
  });
  test(
    'typed memory, plain strings, TTL and files have Legado lifetimes',
    () async {
      final cache = LegadoCache();
      final frame = await cache.begin(now: 100);
      expect(frame.invoke('get', ['n']), isNull);
      frame.invoke('put', ['n', '13', 3]);
      frame.invoke('putFile', ['n', '文件', 5]);
      frame.invoke('putMemory', [
        'n',
        {'name': '章'},
        0,
      ]);
      expect(frame.invoke('getInt', ['n']), 13);
      expect(frame.invoke('getFromMemory', ['n']), {'name': '章'});
      frame.invoke('putMemory', ['n', '二', 0]);
      expect(frame.invoke('get', ['n']), '二');
      expect(frame.invoke('get', ['n', true]), '13');
      frame.invoke('deleteMemory', ['n']);
      expect(frame.invoke('get', ['n']), '13');
      frame.invoke('put', ['v', '12.5', 0]);
      expect(frame.invoke('getInt', ['v']), isNull);
      expect(frame.invoke('getDouble', ['v']), 12.5);
      expect(frame.invoke('getFromMemory', ['v']), '12.5');
      await cache.commit(frame, () {});
      final next = await cache.begin(now: 3100);
      expect(next.invoke('get', ['n']), isNull);
      expect(next.invoke('getFile', ['n']), '文件');
      next.invoke('delete', ['v']);
      await cache.commit(next, () {});
      final expired = await cache.begin(now: 5100);
      expect(expired.invoke('getFile', ['n']), isNull);
      expect(expired.invoke('get', ['v']), isNull);
      expect(
        () => expired.invoke('putFile', ['n', 'x' * 131072, 0]),
        throwsFormatException,
      );
      expect(
        () => expired.invoke('put', ['x\x00', '1', 0]),
        throwsFormatException,
      );
    },
  );
  test(
    'disjoint concurrent writes merge and stale changes cannot reverse deletion',
    () async {
      final cache = LegadoCache();
      final earlier = await cache.begin(), later = await cache.begin();
      earlier.invoke('put', ['keep', 'one', 0]);
      earlier.invoke('put', ['conflict', 'stale', 0]);
      later.invoke('delete', ['conflict']);
      later.invoke('putFile', ['second', 'two', 0]);
      await Future.wait([
        cache.commit(later, () {}),
        cache.commit(earlier, () {}),
      ]);
      final after = await cache.begin();
      expect(after.invoke('get', ['keep']), 'one');
      expect(after.invoke('getFile', ['second']), 'two');
      expect(after.invoke('get', ['conflict']), isNull);
    },
  );
  test(
    'restart only recovers this reviewed rule and revision, cancellation rolls back',
    () async {
      final db = AppDatabase.memory();
      addTearDown(db.close);
      final source = _source();
      final revisions = BookSiteRevisions(db);
      await revisions.change(source.id);
      LegadoCache open({BookSource? other, String policy = 'p'}) =>
          LegadoCache(BookLegadoCache(db, other ?? source, policy));
      final first = open();
      final old = await first.begin();
      old.invoke('putMemory', [
        'ephemeral',
        {'marker': 'secret-value'},
        0,
      ]);
      old.invoke('putFile', ['../not-a-path', '小说', 0]);
      old.invoke('put', ['plain', 'data', 0]);
      old.saveBookValue('first', 'custom', '卷一');
      old.saveBookValue('second', 'intro', '二十章');
      expect(
        () => old.saveBookValue('first', 'custom', 'a' * 4097),
        throwsFormatException,
      );
      old.saveChoices({'分类': '推荐'});
      await first.commit(old, () {});
      final saved = await db.rows(
        "SELECT key,value FROM app_meta WHERE key GLOB 'legado_cache_v1:*'",
      );
      expect(saved, hasLength(1));
      expect(jsonEncode(saved), isNot(contains('secret-value')));
      final restored = await open().begin();
      expect(restored.bookValue('first', 'custom'), '卷一');
      expect(restored.bookValue('first', 'intro'), isNull);
      expect(restored.bookValue('second', 'intro'), '二十章');
      expect(restored.invoke('get', ['bfirst.custom']), isNull);
      expect(restored.info, {'分类': '推荐'});
      expect(restored.invoke('getFromMemory', ['ephemeral']), isNull);
      expect(restored.invoke('getFile', ['../not-a-path']), '小说');
      expect(restored.invoke('get', ['plain']), 'data');
      expect(
        (await open(policy: 'changed').begin()).invoke('get', ['plain']),
        isNull,
      );
      expect(
        (await open(
          other: _source(name: '修订版'),
        ).begin()).invoke('get', ['plain']),
        isNull,
      );
      final abort = await first.begin();
      abort.invoke('put', ['plain', 'abort', 0]);
      var checks = 0;
      await expectLater(
        first.commit(abort, () {
          if (++checks == 3) throw const RequestCancelled();
        }),
        throwsA(isA<RequestCancelled>()),
      );
      expect((await open().begin()).invoke('get', ['plain']), 'data');
      await revisions.change(source.id);
      expect((await open().begin()).invoke('get', ['plain']), isNull);
      await expectLater(
        first.commit(abort, () {}),
        throwsA(isA<RequestCancelled>()),
      );
    },
  );
}

import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/legado/legado_detail_scope.dart';
import 'package:zero_player/features/books/data/legado/legado_script.dart'
    show legadoScopeLimit;
import 'package:zero_player/features/books/domain/legado_source.dart';

void main() {
  const rules = {
    'infoInit': '@js:JSON.parse(result).editions',
    'toc': r'$[1].path',
  };
  LegadoDetailScope? prepare(
    Object? row, [
    Map<String, String> values = const {},
  ]) => LegadoDetailScope.capture(
    rules,
    'page',
    row,
    values,
    legadoVariables(values),
  );

  test(
    'only a long non-sensitive variable can outlive a detail field in memory',
    () {
      final long = '叶' * 5000;
      final data = [
        {'path': '/first'},
        {'path': '/last'},
      ];
      final saved = {'edition': '2', 'memo': long};
      final scope = prepare(data, saved)!;
      final variables = Map.of(legadoVariables(saved));
      final row = scope.resume('page', variables, () => fail('repeated init'));
      expect(row, data);
      expect(variables, saved);
      expect(legadoVariables(variables), {'edition': '2'});
      for (final key in [
        'cookie',
        'sessionKey',
        'authToken',
        'password',
        'api_key',
        'x' * 129,
      ]) {
        expect(prepare(data, {key: long}), isNull, reason: key);
      }
      expect(prepare(data, {'memo': '$long\x00'}), isNull);
      expect(prepare(data, {'cookie': 'short'}), isNull);
      expect(
        prepare(data, {for (var i = 0; i < 65; i++) 'key$i': 'a'}),
        isNull,
      );
    },
  );

  test('bounded dynamic results and temporary values share a UTF-8 budget', () {
    final half = 'a' * (legadoScopeLimit ~/ 2);
    expect(prepare(half)!.bytes, half.length + 2);
    expect(prepare({'payload': half}, {'memo': half}), isNull);
    expect(prepare('叶' * (legadoScopeLimit ~/ 2)), isNull);
    final cyclic = <dynamic>[];
    cyclic.add(cyclic);
    expect(prepare(cyclic), isNull);
    expect(prepare(Object()), isNull);
  });

  test(
    'static scopes are reconstructed without keeping the original parse tree',
    () {
      const select = {'infoInit': '.detail', 'toc': 'a@href'};
      final scope = LegadoDetailScope.capture(
        select,
        Object(),
        Object(),
        {},
        {},
      )!;
      expect(scope.bytes, 0);
      expect(scope.resume('page', {}, () => 'selected'), 'selected');
    },
  );
}

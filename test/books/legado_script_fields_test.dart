import 'package:flutter_test/flutter_test.dart';
import 'package:zero_player/features/books/data/legado/legado_script_fields.dart';

void main() {
  test(
    'a script replacement starts outside strings, literal patterns, templates and comments',
    () {
      const code = r'''
      const text="##";
      const original=/[#]##/;
      const n=3 / 2; // ##first
      const example=`a##${n+1}`;
      result.replace(/##/g,'##') /* ## */##广告##$1''';
      expect(legadoScriptReplacement(code), code.indexOf('##广告'));
      expect(legadoScriptReplacement(r'''result.replace(/##/g,"##")'''), -1);
      expect(legadoScriptReplacement(r'##{{book.name}}'), 0);
    },
  );
  test(
    'only genuine slots become parameters and the source keeps its own captures',
    () {
      final values = <(String, bool)>[];
      final output = bindLegadoScriptFields(
        r'''
      // {{$.ignored}}
      const re=/@get:{ignored}/;
      const x="id:{{$.data['key']}}/@get:{bid}".trim();
      const y=`at:{{$.title}}:${('/{{$.id}}').length}`;
      return [x,y,{{$.n}},'ab'.replace(/(a)/,'$1')];''',
        captures: false,
        bind: (field, quoted) {
          values.add((field, quoted));
          return 'fields[${values.length - 1}]';
        },
      );
      expect(values, [
        (r"{{$.data['key']}}", true),
        ('@get:{bid}', true),
        (r'{{$.title}}', true),
        (r'{{$.id}}', true),
        (r'{{$.n}}', false),
      ]);
      expect(
        output,
        contains(r'''("id:"+fields[0]+"/"+fields[1]+"").trim()'''),
      );
      expect(output, contains(r'${fields[2]}'));
      expect(output, contains(r"replace(/(a)/,'$1')"));
    },
  );
  test('regex fields can bind a whole match and groups up to two digits', () {
    final captured = <String>[];
    bindLegadoScriptFields(
      r'''"/$0/$12/"+$1''',
      captures: true,
      bind: (value, quoted) {
        captured.add(value);
        return 'slot';
      },
    );
    expect(captured, [r'$0', r'$12', r'$1']);
  });
  test('unclosed strings and excessive template nesting are rejected', () {
    for (final code in ['"open', List.filled(15, r'`${').join()]) {
      expect(
        () => bindLegadoScriptFields(
          code,
          captures: false,
          bind: (_, _) => 'data',
        ),
        throwsFormatException,
      );
    }
  });
}

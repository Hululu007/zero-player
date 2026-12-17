import 'dart:convert';
import 'dart:math' as math;

import '../../domain/book.dart';
import 'legado_script_budget.dart';
import 'legado_script_stub.dart'
    if (dart.library.ui) 'legado_script_flutter.dart'
    as engine;

Map<String, Object> legadoChapterData(BookChapter item, int position) => {
  'index': position,
  'url': item.request.isEmpty ? item.uri.toString() : item.request,
  'title': item.title,
  'tag': item.updatedLabel,
  'isVip': item.isVip,
  'isPay': item.isPaid,
  'isVolume': false,
};

/// The one-based index and gInt in formatJs belong to the merged catalogue.
/// This runtime has no document bridge. Only the title can be changed.
List<BookChapter> formatLegadoTitles(List<BookChapter> chapters, String code) {
  if (code.isEmpty || chapters.isEmpty) return chapters;
  if (code.startsWith('@js:')) code = code.substring(4);
  if (code.startsWith('<js>') && code.endsWith('</js>')) {
    code = code.substring(4, code.length - 5);
  }
  final formatted = <BookChapter>[];
  num counter = 0;
  for (var start = 0; start < chapters.length; start += 256) {
    final end = math.min(chapters.length, start + 256);
    final rows = [
      for (var i = start; i < end; i++) legadoChapterData(chapters[i], i),
    ];
    LegadoScriptBudget().chargeJson(rows);
    final result = engine.evaluateLegadoScript(
      'delete globalThis.sendMessage; function __zpLegadoBindings() {return [];} '
          'var rows=${jsonEncode(rows)}, gInt=$counter, code=${jsonEncode(code)};',
      r'''
      (() => {
        const titles = [];
        for (const chapter of rows) {
          let title=chapter.title, index=chapter.index+1;
          chapter.getTitle=()=>chapter.title;
          chapter.getUrl=()=>chapter.url;
          chapter.getIndex=()=>chapter.index;
          try {
            const value=eval(code);
            titles.push(value == null ? null : String(value).slice(0,160));
          } catch (_) {
            titles.push(null);
          }
        }
        return [gInt,titles];
      })()
      ''',
      (_) => '',
    );
    final data = result.value;
    if (result.failed ||
        data is! List ||
        data.length != 2 ||
        data[1] is! List ||
        (data[1] as List).length != rows.length) {
      return chapters;
    }
    final values = data[1] as List;
    if (data[0] is num && (data[0] as num).isFinite) counter = data[0] as num;
    for (var i = start; i < end; i++) {
      final title = bookLabel(values[i - start]);
      formatted.add(
        chapters[i].forDownload(
          position: i,
          keepBody: true,
          formattedTitle: title.isEmpty ? null : title,
        ),
      );
    }
  }
  return formatted;
}

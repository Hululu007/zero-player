import '../../domain/book.dart';

// StringExtensions.isTrue in Legado also accepts selected text, markup,
// icon URLs, prices, etc. The literal null is case-sensitive.
bool legadoChapterFlag(String value) {
  if (value == 'null') return false;
  return !const {
    '',
    'false',
    'no',
    'not',
    '0',
    '0.0',
  }.contains(value.trim().toLowerCase());
}

/// A heading is visible to catalogue scripts, but has no fetchable address.
/// Its source URL (or Legado's title + row number) is only a script value.
final class LegadoVolume {
  const LegadoVolume(this.title, this.url, this.tag, this.vip, this.paid);
  final String title, url, tag;
  final bool vip, paid;

  Map<String, Object> bindings(int index) => {
    'index': index,
    'title': title,
    'url': url,
    'tag': tag,
    'isVip': vip,
    'isPay': paid,
    'isVolume': true,
  };
}

/// Keep one order across real chapters and headings. URL de-duplication
/// precedes numbering, including when a later page repeats earlier rows.
final class LegadoCatalog {
  LegadoCatalog({required this.keepLast});

  final bool keepLast;
  final _order = <String, BookChapter?>{};
  final _volumes = <String, LegadoVolume>{};
  int _size = 0;
  // Charge a shared, immutable book snapshot only once. Replacing a
  // duplicate chapter releases the snapshot when its last reference goes.
  final _references = Map<Map<String, String>, int>.identity();
  void _account(BookChapter chapter, int delta) {
    _size += delta * chapter.chapterVariableSize;
    final scope = chapter.catalogVariables;
    if (scope.isEmpty) return;
    final before = _references[scope] ?? 0;
    final count = before + delta;
    if (count == 0) {
      _references.remove(scope);
      _size -= chapter.catalogVariableSize;
    } else {
      if (before == 0) _size += chapter.catalogVariableSize;
      _references[scope] = count;
    }
  }

  int get length => _order.length - _volumes.length;
  bool get isNotEmpty => length != 0;
  bool get hasVolumes => _volumes.isNotEmpty;

  void _checkSize() {
    if (_order.length > bookTransferCatalogLimit) {
      throw const FormatException('目录超过 $bookTransferCatalogLimit 章，未完整加载');
    }
    if (_size > 1024 * 1024) {
      throw const FormatException('目录变量超过大小限制，未覆盖原目录');
    }
  }

  void chapter(BookChapter item, {String? key}) {
    final id = key ?? item.id;
    final previous = _order[id];
    if (previous != null) {
      if (!keepLast) return;
      _order.remove(id);
      _account(previous, -1);
    }
    _order[id] = item;
    _account(item, 1);
    _checkSize();
  }

  void volume(LegadoVolume item) {
    final key = '\x00volume:${item.url}';
    final previous = _volumes[key];
    if (previous != null) {
      if (!keepLast) return;
      _order.remove(key);
      _size -=
          previous.title.length + previous.tag.length + previous.url.length;
    }
    _volumes[key] = item;
    _order[key] = null;
    _size += item.title.length + item.tag.length + item.url.length;
    _checkSize();
  }

  void addPage(List<BookChapter> chapters, Map<int, LegadoVolume> headings) {
    var offset = 0;
    for (var i = 0; i < chapters.length + headings.length; i++) {
      if (headings[i] case final heading?) {
        volume(heading);
      } else {
        chapter(chapters[offset++]);
      }
    }
  }

  ({List<BookChapter> chapters, Map<int, LegadoVolume> headings}) ordered({
    bool reverse = false,
    bool index = false,
  }) {
    final headings = <int, LegadoVolume>{};
    final chapters = <BookChapter>[];
    var i = 0;
    for (final entry in _order.entries) {
      final position = reverse ? _order.length - 1 - i : i;
      final item = entry.value;
      if (item == null) {
        headings[position] = _volumes[entry.key]!;
      } else {
        chapters.add(
          index ? item.forDownload(position: position, keepBody: true) : item,
        );
      }
      i++;
    }
    return (
      chapters: reverse ? chapters.reversed.toList() : chapters,
      headings: headings,
    );
  }
}

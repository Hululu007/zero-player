import 'dart:typed_data';

/// Outline lookup for Legado QueryTTF. No fonts are installed or handed to
/// the platform renderer. Instructions, hinting and layout are not executed.
final class LegadoTtf {
  LegadoTtf(List<int> bytes) {
    _require(bytes.length <= byteLimit);
    final font = _Table(
      ByteData.sublistView(
        bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
      ),
    );
    _require(const {0x10000, 0x74727565}.contains(font.u32(0)));
    final count = font.u16(4);
    _require(count <= 128);
    final tables = <String, _Table>{};
    for (var i = 0; i < count; i++) {
      final start = 12 + i * 16;
      final tag = String.fromCharCodes([
        for (var k = 0; k < 4; k++) font.u8(start + k),
      ]);
      _require(!tables.containsKey(tag));
      tables[tag] = font.part(font.u32(start + 8), font.u32(start + 12));
    }
    _Table table(String name) =>
        tables[name] ?? (throw const FormatException('字体缺少必要的数据表'));
    final head = table('head');
    final format = head.u16(50);
    _require(format <= 1);
    final num = table('maxp').u16(4);
    _require(num > 0 && num <= 16384);
    final loca = table('loca');
    _glyphs = table('glyf');
    var last = 0;
    for (var i = 0; i <= num; i++) {
      final offset = format == 0 ? loca.u16(i * 2) * 2 : loca.u32(i * 4);
      _require(offset >= last && offset <= _glyphs.length);
      _offsets.add(offset);
      last = offset;
    }
    _readMap(table('cmap'));
  }

  static const byteLimit = 1024 * 1024;
  late final _Table _glyphs;
  final _offsets = <int>[];
  final _ids = <int, int>{};
  final _shapes = <int, String?>{};
  int _remainingPoints = 240000;
  late final Map<String, int> _reverse = _buildReverse();

  static void _require(bool ok) {
    if (!ok) throw const FormatException('TrueType 字形格式或大小无效');
  }

  static bool isBlank(int code) => const {
    9,
    32,
    160,
    0x2002,
    0x2003,
    0x2007,
    0x200a,
    0x200b,
    0x200c,
    0x200d,
    0x202f,
    0x205f,
  }.contains(code);

  int glyphId(int code) => _ids[code] ?? 0;
  String? shape(int code) => byId(glyphId(code));
  int unicode(String? value) => value == null ? 0 : _reverse[value] ?? 0;
  String? byId(int id) {
    if (id <= 0 || id + 1 >= _offsets.length) return null;
    return _shapes.putIfAbsent(id, () {
      final start = _offsets[id], length = _offsets[id + 1] - start;
      if (length == 0) return null;
      final data = _glyphs.part(start, length);
      final contours = data.s16(0);
      if (contours < 0) return _compound(data);
      if (contours == 0) return null;
      final n = data.u16(8 + contours * 2) + 1;
      _remainingPoints -= n;
      _require(n <= 8192 && _remainingPoints >= 0);
      var pos = 10 + contours * 2;
      pos += 2 + data.u16(pos);
      final flags = <int>[];
      while (flags.length < n) {
        final flag = data.u8(pos++);
        final repeat = flag & 8 == 0 ? 1 : data.u8(pos++) + 1;
        _require(flags.length + repeat <= n);
        for (var j = 0; j < repeat; j++) {
          flags.add(flag);
        }
      }
      // Equivalent outlines may use different flag runs or short deltas.
      // Compare decoded coordinate deltas, independent of the instructions.
      int delta(int flag, int short, int same) {
        if (flag & short != 0) {
          final v = data.u8(pos++);
          return flag & same != 0 ? v : -v;
        }
        if (flag & same != 0) return 0;
        pos += 2;
        return data.s16(pos - 2);
      }

      final x = [for (final f in flags) delta(f, 2, 16)];
      return [
        for (var i = 0; i < n; i++) '${x[i]},${delta(flags[i], 4, 32)}',
      ].join('|');
    });
  }

  String _compound(_Table glyph) {
    var p = 10;
    final parts = <String>[];
    int word() {
      p += 2;
      return glyph.u16(p - 2);
    }

    double scale() => word() / 16384;
    while (true) {
      _require(parts.length < 128);
      final flags = word(), index = word();
      _require(index + 1 < _offsets.length);
      int argument() {
        final value = flags & 1 == 0 ? glyph.u8(p++) : word();
        return flags & 2 == 0 ? value : value.toSigned(flags & 1 == 0 ? 8 : 16);
      }

      final a = argument(), b = argument();
      double x = 0, y = 0, xy = 0, yx = 0;
      if (flags & 8 != 0) {
        x = y = scale();
      } else if (flags & 64 != 0) {
        x = scale();
        y = scale();
      } else if (flags & 128 != 0) {
        x = scale();
        xy = scale();
        yx = scale();
        y = scale();
      }
      parts.add(
        '{flags:$flags,glyphIndex:$index,arg1:$a,arg2:$b,xScale:$x,scale01:$xy,scale10:$yx,yScale:$y}',
      );
      if (flags & 32 == 0) break;
    }
    return '[${parts.join(',')}]';
  }

  Map<String, int> _buildReverse() {
    final map = <String, int>{};
    for (final entry in _ids.entries) {
      final value = byId(entry.value);
      if (value != null && value.isNotEmpty) map[value] = entry.key;
    }
    return map;
  }

  String replace(String text, LegadoTtf reference, bool filter) {
    final result = StringBuffer();
    final matched = <int, int>{};
    for (final code in text.runes) {
      if (isBlank(code)) {
        result.writeCharCode(code);
        continue;
      }
      final id = glyphId(code);
      final value = byId(id);
      if (filter && value == null) continue;
      final correct = matched.putIfAbsent(id, () => reference.unicode(value));
      result.writeCharCode(correct == 0 ? code : correct);
    }
    return result.toString();
  }

  void _readMap(_Table table) {
    final count = table.u16(2);
    _require(count <= 128);
    int best = 0, offset = 0;
    for (var i = 0; i < count; i++) {
      final pos = 4 + 8 * i;
      final platform = table.u16(pos), encoding = table.u16(pos + 2);
      if (platform != 0 &&
          !(platform == 3 && (encoding == 1 || encoding == 10)) &&
          !(platform == 1 && encoding == 0)) {
        continue;
      }
      final sub = table.u32(pos + 4);
      final score = switch (table.u16(sub)) {
        12 => 5,
        13 => 4,
        4 => 3,
        6 => 2,
        0 => 1,
        _ => 0,
      };
      if (score > best) {
        best = score;
        offset = sub;
      }
    }
    _require(best > 0);
    final fmt = table.u16(offset);
    final t = table.part(
      offset,
      fmt >= 12 ? table.u32(offset + 4) : table.u16(offset + 2),
    );
    var budget = 65536;
    void add(int code, int id) {
      _require(--budget >= 0 && code <= 0x10ffff && id + 1 < _offsets.length);
      if (id != 0 && (code < 0xd800 || code > 0xdfff)) _ids[code] = id;
    }

    if (fmt == 0) {
      for (var i = 0; i < 256; i++) {
        add(i, t.u8(6 + i));
      }
    } else if (fmt == 6) {
      final start = t.u16(6), n = t.u16(8);
      for (var i = 0; i < n; i++) {
        add(start + i, t.u16(10 + 2 * i));
      }
    } else if (fmt == 4) {
      final n = t.u16(6) ~/ 2;
      _require(n > 0 && n <= 16384);
      for (var i = 0; i < n; i++) {
        final end = t.u16(14 + 2 * i), start = t.u16(16 + 2 * n + 2 * i);
        final delta = t.s16(16 + 4 * n + 2 * i), pos = 16 + 6 * n + 2 * i;
        final range = t.u16(pos);
        _require(start <= end);
        for (var c = start; c <= end && c != 0xffff; c++) {
          final raw = range == 0 ? c : t.u16(pos + range + 2 * (c - start));
          add(c, range != 0 && raw == 0 ? 0 : (raw + delta) & 65535);
        }
      }
    } else {
      final n = t.u32(12);
      _require(n <= 65536);
      for (var i = 0; i < n; i++) {
        final p = 16 + 12 * i;
        final start = t.u32(p), end = t.u32(p + 4), id = t.u32(p + 8);
        _require(start <= end);
        for (var c = start; c <= end; c++) {
          add(c, fmt == 13 ? id : id + c - start);
        }
      }
    }
  }
}

final class _Table {
  const _Table(this.data);
  final ByteData data;
  int get length => data.lengthInBytes;
  void check(int start, int size) {
    if (start < 0 || size < 0 || start + size > length) {
      throw const FormatException('TrueType 数据不完整');
    }
  }

  _Table part(int offset, int size) {
    check(offset, size);
    return _Table(ByteData.sublistView(data, offset, offset + size));
  }

  int u8(int p) {
    check(p, 1);
    return data.getUint8(p);
  }

  int u16(int p) {
    check(p, 2);
    return data.getUint16(p);
  }

  int s16(int p) {
    check(p, 2);
    return data.getInt16(p);
  }

  int u32(int p) {
    check(p, 4);
    return data.getUint32(p);
  }
}

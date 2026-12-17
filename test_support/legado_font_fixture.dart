import 'dart:typed_data';

/// Small SFNT with one simple outline and a Unicode format 12 character map.
Uint8List testLegadoFont(int code, {bool longOffset = false}) {
  final bytes = Uint8List(244);
  final data = ByteData.sublistView(bytes);
  void u16(int p, int v) => data.setUint16(p, v);
  void u32(int p, int v) => data.setUint32(p, v);
  u32(0, 0x10000);
  u16(4, 5);
  var entry = 12;
  void table(String name, int start, int size) {
    bytes.setAll(entry, name.codeUnits);
    u32(entry + 8, start);
    u32(entry + 12, size);
    entry += 16;
  }

  table('head', 92, 54);
  table('maxp', 148, 6);
  table('loca', 156, 12);
  table('glyf', 168, 18);
  table('cmap', 188, 40);
  u16(142, longOffset ? 1 : 0);
  u16(152, 2);
  if (longOffset) {
    u32(164, 18);
  } else {
    u16(160, 9);
  }
  u16(168, 1);
  u16(178, 1);
  bytes.setAll(182, [0x3b, 1, 8, 12]); // two repeated flags, X deltas
  // Only X is short. Positive X values, Y stays at zero.
  u16(190, 1);
  u16(192, 3);
  u16(194, 10);
  u32(196, 12);
  u16(200, 12);
  u32(204, 28);
  u32(212, 1);
  u32(216, code);
  u32(220, code);
  u32(224, 1);
  return bytes;
}

import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';

Uint8List sampleKindle({
  bool kf8 = false,
  bool protected = false,
  String? markup,
  bool windows1252 = false,
}) {
  final encoding = windows1252 ? latin1 : utf8;
  final text = encoding.encode(
    markup ??
        (windows1252
            ? '<html><body><p>Legacy Kindle text</p></body></html>'
            : '<html><body><h1>第一章</h1><p>电子书格式测试正文</p>'
                  '<mbp:pagebreak/><h1>第二章</h1><p>续读位置示例</p></body></html>'),
  );
  final title = encoding.encode(windows1252 ? 'Kindle legacy' : 'Kindle 格式示例');
  const firstRecord = 96;
  const recordHeader = 280;
  final source = Uint8List(
    firstRecord + recordHeader + title.length + text.length,
  );
  final data = ByteData.sublistView(source);
  source.setRange(60, 68, ascii.encode('BOOKMOBI'));
  data.setUint16(76, 2);
  data.setUint32(78, firstRecord);
  final textOffset = firstRecord + recordHeader + title.length;
  data.setUint32(86, textOffset);
  data.setUint16(firstRecord, 1);
  data.setUint32(firstRecord + 4, text.length);
  data.setUint16(firstRecord + 8, 1);
  data.setUint16(firstRecord + 10, 4096);
  data.setUint16(firstRecord + 12, protected ? 2 : 0);
  const mobi = firstRecord + 16;
  source.setRange(mobi, mobi + 4, ascii.encode('MOBI'));
  data.setUint32(mobi + 4, recordHeader - 16);
  data.setUint32(mobi + 8, 2);
  data.setUint32(mobi + 12, windows1252 ? 1252 : 65001);
  data.setUint32(mobi + 20, kf8 ? 8 : 6);
  data.setUint32(mobi + 68, recordHeader);
  data.setUint32(mobi + 72, title.length);
  for (final offset in [24, 28, 92, 152, 176, 228, 232, 236, 244]) {
    data.setUint32(mobi + offset, 0xffffffff);
  }
  source.setRange(firstRecord + recordHeader, textOffset, title);
  source.setRange(textOffset, source.length, text);
  return source;
}

Uint8List sampleMobiWithDirectory() {
  const prefix = '<html><body><p>序章。😀</p><mbp:pagebreak/>';
  final base = sampleKindle(markup: '$prefix<p>原有章正文。</p></body></html>');
  final records = _fixtureKindleRecords(base);
  const title = '前言';
  final nextLabel = 1 + utf8.encode(title).length;
  ByteData.sublistView(records.first).setUint32(0xf4, records.length);
  return _buildKindleFixture(base, [
    ...records,
    ..._fixtureIndex(
      [
        (name: '0', control: 3, values: [0, 0]),
        (
          name: '1',
          control: 3,
          values: [utf8.encode(prefix).length, nextLabel],
        ),
      ],
      [1, 1, 1, 0, 3, 1, 2, 0],
      strings: [title, '目录提供的章名'],
    ),
  ]);
}

const _kindleFixtureStyles = [
  '/* 页边 */ p { margin-left: 1em; }',
  '#original-map { font-style: italic; }',
];
const _kindleFixtureImage =
    '<img src="kindle:embed:0001?mime=image/png" alt=""/>';

Uint8List sampleStyledKindle(
  String body, {
  List<String> styles = _kindleFixtureStyles,
}) => sampleIndexedKindle(
  '<html><head>${_kindleStylesheetLinks(styles)}</head><body>$body'
  '$_kindleFixtureImage</body></html>',
  styles: styles,
);

String _kindleStylesheetLinks(List<String> styles) => [
  for (var i = 1; i <= styles.length; i++)
    '<link rel="stylesheet" type="text/css" '
        'href="kindle:flow:${i.toRadixString(32).padLeft(4, '0')}?mime=text/css"/>',
].join();

typedef _Kf8FixtureRow = ({String name, int control, List<int> values});
const kindleFixturePosition = 'kindle:pos:fid:0000:off:0000000000';

Uint8List sampleFragmentedKindle(
  List<({List<String> skeleton, List<String> fragments})> chapters, {
  ({int fragment, String marker})? navigation,
}) {
  final baseline = sampleKindle(kf8: true);
  final directory = ByteData.sublistView(baseline);
  final header = baseline.sublist(
    directory.getUint32(78),
    directory.getUint32(86),
  );
  final primary = BytesBuilder(copy: false);
  final skeletons = <_Kf8FixtureRow>[];
  final fragments = <_Kf8FixtureRow>[];
  final offset = navigation == null
      ? 0
      : _fixturePositionOffset(chapters, navigation);
  final href = navigation == null
      ? kindleFixturePosition
      : 'kindle:pos:fid:${_fixtureBase32(navigation.fragment, 4)}:off:${_fixtureBase32(offset, 10)}';
  Uint8List encode(String text) =>
      utf8.encode(text.replaceAll(kindleFixturePosition, href));
  for (final (number, chapter) in chapters.indexed) {
    final pieces = [...chapter.skeleton];
    final links = _kindleStylesheetLinks(_kindleFixtureStyles);
    pieces[0] = '<html><head>$links</head><body>${pieces.first}';
    final image = number == chapters.length - 1 ? _kindleFixtureImage : '';
    pieces[pieces.length - 1] = '${pieces.last}$image</body></html>';
    _appendKf8FixturePart(
      number,
      pieces.map(encode).toList(),
      chapter.fragments.map(encode).toList(),
      primary,
      skeletons,
      fragments,
    );
  }
  final body = primary.takeBytes();
  final records = <List<int>>[header, body];
  final fields = ByteData.sublistView(header);
  fields.setUint32(0xfc, records.length);
  records.addAll(_fixtureIndex(skeletons, const [1, 1, 3, 0, 6, 2, 12, 0]));
  if (fragments.isNotEmpty) {
    fields.setUint32(0xf8, records.length);
    records.addAll(
      _fixtureIndex(
        fragments,
        const [2, 1, 1, 0, 3, 1, 2, 0, 4, 1, 4, 0, 6, 2, 8, 0],
        strings: const ["P-//*[@aid='fixture']"],
      ),
    );
  }
  final start = navigation == null
      ? null
      : _fixtureNavigation(
          records,
          header,
          fragments,
          body.length,
          navigation.fragment,
          offset,
        );
  _addKindleResources(records, header, body, _kindleFixtureStyles);
  if (start != null) records[0] = _fixtureReadingStart(header, start);
  return _buildKindleFixture(baseline, records);
}

int _fixturePositionOffset(
  List<({List<String> skeleton, List<String> fragments})> chapters,
  ({int fragment, String marker}) navigation,
) {
  final raw = chapters
      .expand((chapter) => chapter.fragments)
      .elementAt(navigation.fragment);
  final marker = raw.indexOf(navigation.marker);
  if (marker == -1) throw ArgumentError('The navigation target is missing');
  return utf8.encode(raw.substring(0, marker)).length;
}

String _fixtureBase32(int offset, int width) =>
    offset.toRadixString(32).toUpperCase().padLeft(width, '0');

int _fixtureNavigation(
  List<List<int>> records,
  Uint8List header,
  List<_Kf8FixtureRow> fragments,
  int end,
  int fragment,
  int offset,
) {
  final fields = ByteData.sublistView(header);
  final begin = int.parse(fragments.first.name);
  final target = int.parse(fragments[fragment].name) + offset;
  const parentLabel = 'Route entries';
  final childLabel =
      _fixtureVarInt(parentLabel.length).length + parentLabel.length;
  fields.setUint32(0xf4, records.length);
  records.addAll(
    _fixtureIndex(
      [
        (
          name: '000',
          control: 0xef,
          values: [begin, end - begin, 0, 0, 1, 1, 0, 0],
        ),
        (
          name: '001',
          control: 0x9f,
          values: [target, end - target, childLabel, 1, 0, fragment, offset],
        ),
      ],
      const [
        1,
        1,
        1,
        0,
        2,
        1,
        2,
        0,
        3,
        1,
        4,
        0,
        4,
        1,
        8,
        0,
        21,
        1,
        16,
        0,
        22,
        1,
        32,
        0,
        23,
        1,
        64,
        0,
        6,
        2,
        128,
        0,
      ],
      strings: const [parentLabel, 'Route checkpoint'],
    ),
  );
  fields.setUint32(0x104, records.length);
  records.addAll(
    _fixtureIndex(
      [
        (name: 'text', control: 3, values: [0, fragment, offset]),
      ],
      const [1, 1, 1, 0, 6, 2, 2, 0],
      strings: const ['Start here'],
    ),
  );
  return target;
}

Uint8List _fixtureReadingStart(Uint8List header, int target) =>
    _fixtureExth(header, [(116, target)]);

Uint8List _fixtureExth(Uint8List header, List<(int, int)> entries) {
  final fields = ByteData.sublistView(header);
  final start = 16 + fields.getUint32(20);
  final flags = fields.getUint32(0x80);
  final previous = flags & 0x40 == 0 ? 0 : fields.getUint32(start + 4);
  final length = 12 + entries.length * 12;
  fields
    ..setUint32(0x54, fields.getUint32(0x54) + length - previous)
    ..setUint32(0x80, flags | 0x40);
  final exth = Uint8List(length)..setRange(0, 4, ascii.encode('EXTH'));
  final table = ByteData.sublistView(exth)
    ..setUint32(4, length)
    ..setUint32(8, entries.length);
  for (final (i, (tag, value)) in entries.indexed) {
    final at = 12 + i * 12;
    table
      ..setUint32(at, tag)
      ..setUint32(at + 4, 12)
      ..setUint32(at + 8, value);
  }
  return Uint8List.fromList([
    ...header.take(start),
    ...exth,
    ...header.skip(start + previous),
  ]);
}

const mobiFixtureFilePosition = '0000000000';

/// A classic PalmDOC section with decimal links and a separate KF8 section
/// whose image comes from before the boundary.
Uint8List sampleCombinedKindle(
  Uint8List kf8,
  String legacyMarkup, {
  required String marker,
  bool windows1252 = false,
  bool legacyProtected = false,
}) {
  final encode = windows1252 ? latin1.encode : utf8.encode;
  final anchor = legacyMarkup.indexOf(marker);
  if (anchor == -1) throw ArgumentError('The MOBI destination is missing');
  final target = encode(legacyMarkup.substring(0, anchor)).length;
  final classic = sampleKindle(
    markup: legacyMarkup.replaceAll(
      mobiFixtureFilePosition,
      target.toString().padLeft(mobiFixtureFilePosition.length, '0'),
    ),
    windows1252: windows1252,
    protected: legacyProtected,
  );
  final records = _fixtureKindleRecords(classic);
  final textLength = records[1].length;
  final header = ByteData.sublistView(records.first)
    ..setUint16(0, 2)
    ..setUint32(0x50, 2)
    ..setUint32(0x68, 6)
    ..setUint16(0xf2, 2)
    ..setUint32(0xf4, records.length);
  records[1] = _fixturePalmDoc(records[1]);
  final origin = encode(
    legacyMarkup.substring(0, legacyMarkup.indexOf('<body>') + 6),
  ).length;
  records.addAll(
    _fixtureMobiNavigation(origin, target, textLength).map(Uint8List.fromList),
  );
  header.setUint32(0x6c, records.length);
  final modern = _fixtureKindleRecords(kf8);
  records.add(_fixtureMoveSharedImage(modern));
  header
    ..setUint32(0xc8, records.length)
    ..setUint32(0xcc, 1);
  records.add(_fixtureFcis(textLength));
  records.add(ascii.encode('BOUNDARY'));
  records[0] = _fixtureExth(records.first, [
    (116, target),
    (121, records.length),
  ]);
  final modernFields = ByteData.sublistView(modern.first);
  final exth = 16 + modernFields.getUint32(20);
  if (modernFields.getUint32(exth + 12) != 116) {
    throw ArgumentError('The KF8 fixture needs a start position');
  }
  final modernTarget = modernFields.getUint32(exth + 20);
  modern[0] = _fixtureExth(modern.first, [(116, target), (116, modernTarget)]);
  return _buildKindleFixture(classic, [
    ...records,
    ...modern,
    const [0xe9, 0x8e, 13, 10],
  ]);
}

List<List<int>> _fixtureMobiNavigation(int begin, int target, int length) {
  const parentLabel = 'Route entries';
  final childLabel =
      _fixtureVarInt(parentLabel.length).length + parentLabel.length;
  return _fixtureIndex(
    [
      (name: '000', control: 0x6f, values: [begin, length - begin, 0, 0, 1, 1]),
      (
        name: '001',
        control: 0x1f,
        values: [target, length - target, childLabel, 1, 0],
      ),
    ],
    const [
      1,
      1,
      1,
      0,
      2,
      1,
      2,
      0,
      3,
      1,
      4,
      0,
      4,
      1,
      8,
      0,
      21,
      1,
      0x10,
      0,
      22,
      1,
      0x20,
      0,
      23,
      1,
      0x40,
      0,
    ],
    strings: const [parentLabel, 'Route checkpoint'],
  );
}

Uint8List _fixturePalmDoc(Uint8List raw) {
  final output = BytesBuilder();
  for (var i = 0; i < raw.length; i += 8) {
    final end = i + 8 < raw.length ? i + 8 : raw.length;
    output
      ..addByte(end - i)
      ..add(Uint8List.sublistView(raw, i, end));
  }
  output.add(const [0, 0x82]);
  return output.takeBytes();
}

Uint8List _fixtureMoveSharedImage(List<Uint8List> modern) {
  final fields = ByteData.sublistView(modern.first)..setUint32(0x50, 2);
  final index = fields.getUint32(0x6c);
  final image = modern.removeAt(index);
  for (final at in [0x70, 0xc0, 0xc8, 0xd0, 0xf4, 0xf8, 0xfc, 0x104]) {
    final offset = fields.getUint32(at);
    if (offset > index && offset != 0xffffffff) {
      fields.setUint32(at, offset - 1);
    }
  }
  return image;
}

List<Uint8List> _fixtureKindleRecords(Uint8List bytes) {
  final directory = ByteData.sublistView(bytes);
  final offsets = [
    for (var i = 0; i < directory.getUint16(76); i++)
      directory.getUint32(78 + i * 8),
    bytes.length,
  ];
  return [
    for (var i = 1; i < offsets.length; i++)
      bytes.sublist(offsets[i - 1], offsets[i]),
  ];
}

void _appendKf8FixturePart(
  int chapter,
  List<List<int>> scaffolding,
  List<List<int>> fragments,
  BytesBuilder primary,
  List<_Kf8FixtureRow> skeletonRows,
  List<_Kf8FixtureRow> fragmentRows,
) {
  if (scaffolding.length != fragments.length + 1) {
    throw ArgumentError('A fragment needs one scaffold boundary');
  }
  final count = fragments.length;
  final start = primary.length;
  for (final slice in scaffolding) {
    primary.add(slice);
  }
  final length = primary.length - start;
  skeletonRows.add((
    name: 'SKEL${chapter.toString().padLeft(10, '0')}',
    control: 10,
    values: [count, count, start, length, start, length],
  ));
  var insertion = start;
  var stored = 0;
  for (final (i, fragment) in fragments.indexed) {
    insertion += scaffolding[i].length;
    fragmentRows.add((
      name: insertion.toString().padLeft(10, '0'),
      control: 15,
      values: [0, chapter, fragmentRows.length, stored, fragment.length],
    ));
    primary.add(fragment);
    insertion += fragment.length;
    stored += fragment.length;
  }
}

List<List<int>> _fixtureIndex(
  List<_Kf8FixtureRow> rows,
  List<int> tags, {
  List<String> strings = const [],
}) {
  final groups = [
    rows.take(1).toList(),
    if (rows.length > 1) rows.skip(1).toList(),
  ];
  final keys = [
    for (final group in groups)
      [
        group.last.name.length,
        ...ascii.encode(group.last.name),
        group.length >> 8,
        group.length & 255,
      ],
  ];
  final tagX = [
    ...ascii.encode('TAGX'),
    0,
    0,
    0,
    16 + tags.length,
    0,
    0,
    0,
    1,
    ...tags,
    0,
    0,
    0,
    1,
  ];
  final root = _fixtureIdxtRows(keys, tagX: tagX);
  ByteData.sublistView(root)
    ..setUint32(36, rows.length)
    ..setUint32(52, strings.isEmpty ? 0 : 1);
  final table = <int>[];
  for (final string in strings) {
    final bytes = utf8.encode(string);
    table.addAll(_fixtureVarInt(bytes.length));
    table.addAll(bytes);
  }
  return [
    root,
    for (final group in groups)
      _fixtureIdxtRows([
        for (final row in group)
          [
            row.name.length,
            ...ascii.encode(row.name),
            row.control,
            for (final value in row.values) ..._fixtureVarInt(value),
          ],
      ]),
    if (strings.isNotEmpty) [...table, 0],
  ];
}

Uint8List _fixtureIdxtRows(List<List<int>> rows, {List<int> tagX = const []}) {
  const headerSize = 0xc0;
  final body = headerSize + tagX.length;
  final end = rows.fold(body, (offset, row) => offset + row.length);
  final idxt = (end + 3) & ~3;
  final record = _kindleIndexHeader((idxt + 4 + rows.length * 2 + 3) & ~3)
    ..setRange(headerSize, body, tagX)
    ..setRange(idxt, idxt + 4, ascii.encode('IDXT'));
  final fields = ByteData.sublistView(record)
    ..setUint32(12, tagX.isEmpty ? 1 : 0)
    ..setUint32(20, idxt)
    ..setUint32(24, rows.length);
  var start = body;
  for (final (i, row) in rows.indexed) {
    fields.setUint16(idxt + 4 + i * 2, start);
    record.setRange(start, start + row.length, row);
    start += row.length;
  }
  return record;
}

List<int> _fixtureVarInt(int value) {
  final result = [0x80 | (value & 127)];
  for (var rest = value >>> 7; rest > 0; rest >>>= 7) {
    result.insert(0, rest & 127);
  }
  return result;
}

Uint8List sampleIndexedKindle(String markup, {List<String> styles = const []}) {
  final simple = sampleKindle(kf8: true, markup: markup);
  final base = ByteData.sublistView(simple);
  final headerOffset = base.getUint32(78);
  final textOffset = base.getUint32(86);
  final header = Uint8List.fromList(simple.sublist(headerOffset, textOffset));
  ByteData.sublistView(header).setUint32(0xfc, 2);
  final text = simple.sublist(textOffset);
  const headerLength = 0xc0;
  final main = _kindleIndexHeader(headerLength + 24);
  main.setRange(headerLength, headerLength + 4, ascii.encode('TAGX'));
  ByteData.sublistView(main)
    ..setUint32(headerLength + 4, 24)
    ..setUint32(headerLength + 8, 1);
  main.setRange(headerLength + 12, headerLength + 24, [
    1,
    1,
    1,
    0,
    6,
    2,
    2,
    0,
    0,
    0,
    0,
    1,
  ]);

  final width = [0x80 | (text.length & 0x7f)];
  for (var rest = text.length >>> 7; rest > 0; rest >>>= 7) {
    width.add(rest & 0x7f);
  }
  final name = ascii.encode('SKEL0000000000');
  final entry = [name.length, ...name, 3, 0x80, 0x80, ...width.reversed];
  final directory = (headerLength + entry.length + 3) & ~3;
  final data = _kindleIndexHeader(directory + 8);
  ByteData.sublistView(data)
    ..setUint32(12, 1)
    ..setUint32(20, directory)
    ..setUint16(directory + 4, headerLength);
  data.setRange(headerLength, headerLength + entry.length, entry);
  data.setRange(directory, directory + 4, ascii.encode('IDXT'));

  final records = <List<int>>[header, text, main, data];
  if (styles.isNotEmpty) _addKindleResources(records, header, text, styles);
  return _buildKindleFixture(simple, records);
}

/// Use a Huffman code for a phrase assembled from two CDIC records.
Uint8List sampleHuffmanKindle(
  Uint8List source, {
  bool navigationTrailer = false,
}) {
  final directory = ByteData.sublistView(source);
  final offsets = [
    for (var i = 0; i < directory.getUint16(76); i++)
      directory.getUint32(78 + i * 8),
    source.length,
  ];
  final header = source.sublist(offsets[0], offsets[1]);
  final fields = ByteData.sublistView(header);
  if (fields.getUint16(0) != 1 || fields.getUint16(8) != 1) {
    throw ArgumentError('Expected a single uncompressed Kindle text record');
  }
  final raw = Uint8List.sublistView(source, offsets[1], offsets[2]);
  final mid = raw.length ~/ 2;
  fields
    ..setUint16(0, 0x4448)
    ..setUint32(0x70, offsets.length - 1)
    ..setUint32(0x74, 3);
  if (navigationTrailer) {
    fields
      ..setUint32(0x68, fields.getUint32(36))
      ..setUint16(0xf2, 2);
  }
  return _buildKindleFixture(source, [
    header,
    if (navigationTrailer) const [0xff, 0, 0x82] else const [0xff],
    for (var i = 2; i < offsets.length - 1; i++)
      Uint8List.sublistView(source, offsets[i], offsets[i + 1]),
    _fixtureHuffTable(),
    _fixtureCdic([
      (const [0xfe, 0xfd], false),
      (raw.sublist(0, mid), true),
    ]),
    _fixtureCdic([(raw.sublist(mid), true)]),
  ]);
}

Uint8List _fixtureHuffTable() {
  const cache = 24;
  const limits = cache + 256 * 4;
  final table = Uint8List(limits + 32 * 8)
    ..setRange(0, 4, ascii.encode('HUFF'));
  final fields = ByteData.sublistView(table)
    ..setUint32(4, cache)
    ..setUint32(8, cache)
    ..setUint32(12, limits);
  for (var i = 0; i < 256; i++) {
    // Terminal 8-bit codes below 0xff select successive dictionary entries.
    fields.setUint32(cache + i * 4, 0xff88);
  }
  fields.setUint32(limits + 7 * 8 + 4, 0xff);
  return table;
}

Uint8List _fixtureCdic(List<(List<int>, bool)> phrases) {
  final count = phrases.length;
  final record = Uint8List(
    16 + count * 4 + phrases.fold(0, (size, phrase) => size + phrase.$1.length),
  )..setRange(0, 4, ascii.encode('CDIC'));
  final fields = ByteData.sublistView(record)
    ..setUint32(4, 16)
    ..setUint32(8, 3)
    ..setUint32(12, 1);
  var offset = 16 + 2 * count;
  for (final (index, (bytes, literal)) in phrases.indexed) {
    fields.setUint16(16 + 2 * index, offset - 16);
    fields.setUint16(offset, (literal ? 0x8000 : 0) | bytes.length);
    record.setRange(offset + 2, offset + 2 + bytes.length, bytes);
    offset += 2 + bytes.length;
  }
  return record;
}

Uint8List _buildKindleFixture(Uint8List base, List<List<int>> records) {
  final prefix = Uint8List(78 + records.length * 8 + 2)..setRange(0, 78, base);
  final offsets = ByteData.sublistView(prefix)..setUint16(76, records.length);
  var offset = prefix.length;
  for (final (index, record) in records.indexed) {
    offsets.setUint32(78 + index * 8, offset);
    offset += record.length;
  }
  final output = BytesBuilder(copy: false)..add(prefix);
  for (final record in records) {
    output.add(record);
  }
  return output.takeBytes();
}

void _addKindleResources(
  List<List<int>> records,
  Uint8List header,
  List<int> primary,
  List<String> styles,
) {
  final flows = [primary, ...styles.map(utf8.encode)];
  final directory = Uint8List(12 + flows.length * 8)
    ..setRange(0, 4, ascii.encode('FDST'));
  final table = ByteData.sublistView(directory)
    ..setUint32(4, 12)
    ..setUint32(8, flows.length);
  final text = BytesBuilder(copy: false);
  var end = 0;
  for (final (i, flow) in flows.indexed) {
    table.setUint32(12 + i * 8, end);
    end += flow.length;
    table.setUint32(16 + i * 8, end);
    text.add(flow);
  }
  ByteData.sublistView(header)
    ..setUint32(4, end)
    ..setUint32(0x6c, records.length)
    ..setUint32(0xc0, records.length + 1)
    ..setUint32(0xc4, flows.length)
    ..setUint32(0xc8, records.length + 2)
    ..setUint32(0xcc, 1);
  records[1] = text.takeBytes();
  records.addAll([
    base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAAD0lEQVR4AQEEAPv/ACGbVAHxARG5rom4AAAAAElFTkSuQmCC',
    ),
    directory,
    _fixtureFcis(end),
  ]);
}

Uint8List _fixtureFcis(int length) {
  final record = Uint8List(32)..setRange(0, 4, ascii.encode('FCIS'));
  ByteData.sublistView(record)
    ..setUint32(4, 20)
    ..setUint32(8, 16)
    ..setUint32(12, 1)
    ..setUint32(20, length)
    ..setUint32(24, 0xffffffff)
    ..setUint32(28, 1);
  return record;
}

Uint8List _kindleIndexHeader(int length) {
  final bytes = Uint8List(length)..setRange(0, 4, ascii.encode('INDX'));
  ByteData.sublistView(bytes)
    ..setUint32(4, 0xc0)
    ..setUint32(24, 1)
    ..setUint32(28, 65001)
    ..setUint32(36, 1);
  return bytes;
}

List<int> samplePdf({
  String? firstPageContent,
  String? secondPageText,
  String? thirdPageText,
  bool splitTextObjects = false,
}) {
  final text =
      firstPageContent ??
      (splitTextObjects
          ? 'BT /F1 20 Tf 50 750 Td (Original WIDE TONE) Tj ET\n'
                'BT /F1 20 Tf 50 700 Td (Tag WIDE) Tj ET\n'
                '0.2 0.4 0.7 rg BT /F2 20 Tf 158 700 Td (TONE) Tj ET\n'
                '0 g BT /F1 20 Tf 242 700 Td (Tail) Tj ET\n'
                'BT /F1 20 Tf 50 650 Td (Other line) Tj ET\n'
                'BT /F1 20 Tf 50 600 Td (Keep SPLI) Tj ET\n'
                '0.2 0.4 0.7 rg BT /F2 20 Tf 158 600 Td (TWORD) Tj ET\n'
                'q 0.2 0.4 0.7 rg 50 560 192 8 re f Q'
          : 'BT /F1 24 Tf 50 700 Td (Hello Technical Book) Tj ET');
  final secondPageContent = secondPageText == null
      ? null
      : 'BT /F1 24 Tf 50 700 Td ($secondPageText) Tj ET';
  final secondPageObject = secondPageContent == null ? 6 : 9;
  final thirdPage =
      9 + (secondPageContent == null ? 0 : 1) + (splitTextObjects ? 1 : 0);
  final thirdPageContent = thirdPageText == null
      ? null
      : 'BT /F1 24 Tf 50 700 Td ($thirdPageText) Tj ET';
  final extraPage = thirdPageText == null ? '' : ' $thirdPage 0 R';
  final boldFont = splitTextObjects
      ? ' /F2 ${secondPageContent == null ? 9 : 10} 0 R'
      : '';
  final regularFont = splitTextObjects ? 'Courier' : 'Helvetica';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R /Outlines 7 0 R >>',
    '<< /Type /Pages /Kids [3 0 R 4 0 R$extraPage] /Count ${thirdPageText == null ? 2 : 3} >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << /Font << /F1 5 0 R$boldFont >> >> /Contents 6 0 R >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << /Font << /F1 5 0 R$boldFont >> >> /Contents $secondPageObject 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /$regularFont >>',
    '<< /Length ${text.length} >>\nstream\n$text\nendstream',
    '<< /Type /Outlines /First 8 0 R /Last 8 0 R /Count 1 >>',
    '<< /Title (Second chapter) /Parent 7 0 R /Dest [4 0 R /Fit] >>',
    if (secondPageContent != null)
      '<< /Length ${secondPageContent.length} >>\nstream\n$secondPageContent\nendstream',
    if (splitTextObjects)
      '<< /Type /Font /Subtype /Type1 /BaseFont /Courier-Bold >>',
    if (thirdPageContent != null) ...[
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << /Font << /F1 5 0 R$boldFont >> >> /Contents ${thirdPage + 1} 0 R >>',
      '<< /Length ${thirdPageContent.length} >>\nstream\n$thirdPageContent\nendstream',
    ],
  ];
  final buffer = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[0];
  for (final (i, object) in objects.indexed) {
    offsets.add(buffer.length);
    buffer.write('${i + 1} 0 obj\n$object\nendobj\n');
  }
  final xref = buffer.length;
  buffer.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    buffer.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  buffer.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n',
  );
  return ascii.encode(buffer.toString());
}

List<int> sampleEpub({
  String image = 'picture.png',
  bool vertical = false,
  int paragraphs = 1,
}) {
  final archive = Archive();
  void add(String name, String text) =>
      archive.addFile(ArchiveFile.string(name, text));
  add(
    'META-INF/container.xml',
    '<container><rootfiles><rootfile full-path="OEBPS/book.opf"/></rootfiles></container>',
  );
  add(
    'OEBPS/book.opf',
    '<package><metadata><title>测试</title><creator>作者</creator></metadata><manifest><item id="a" href="chapter.xhtml" media-type="application/xhtml+xml"/></manifest><spine><itemref idref="a"/></spine></package>',
  );
  add(
    'OEBPS/style.css',
    vertical ? 'body{writing-mode:vertical-rl}' : 'body{}',
  );
  add(
    'OEBPS/chapter.xhtml',
    '<html><head><link rel="stylesheet" href="style.css"/><title>章节</title></head><body><h1>第一章</h1><p>中文正文</p><ruby>漢<rt>hàn</rt></ruby><svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 40"><rect width="120" height="40" fill="#008080"/><text x="5" y="25">Diagram</text></svg><pre><code>docker run hello-world\n  --example</code></pre><img src="$image"/>${List.filled(paragraphs, '<p>阅读示例文字，保留章节内的分页及位置。</p>').join()}<script>alert(1)</script><iframe src="https://evil.test"/><p style="background:url(https://evil.test)">结束</p></body></html>',
  );
  final picture = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAANwAAABaCAIAAABc0a8TAAABvElEQVR4nO3SwUlDYRBG0dRkBy7cW4kNpU4RsspWnr4HEZK58T9wCxi+OafPr4uU6jR+gbQJSuWCUrmgVC4olQtK5YJSuaBULiiVC0rlglK5oFQuKJULSuWCUrmgVC4olQtK5YJSz4by7eP87xv/gdmhvGEdKEdmhxLK3OxQQpmbHUooc7NDCWVudiihzM0OJZS52aGEMjc7lFDmZocSytzsUEKZmx1KKHOzQwllbnYooczNDuUAypfXd7NDmUN57HLx2aEcQ3ngcvHZoZxEuedy8dmhHEb5q8vFZ4dyHuVPl4vPDmUC5cbl4rNDWUH53eXis0N53iMy2PgmDwjKo8YJQgnltnGCUEK5bZwglFBuGycIJZQ3rHOn9iyaHcoWSrND2UJpdihbKM0OZQul2aFsoTQ7lC2UZoeyhdLsUP5xnakWnx1KKHOzQwllbnYooczNDiWUudmhhDI3O5RQ5maHEsrc7FBCmZsdSihzs0MJZW52KKHMzQ4llLnZoYQyNzuUUD4bSunxQalcUCoXlMoFpXJBqVxQKheUygWlckGpXFAqF5TKBaVyQalcUCoXlMoFpXJBqVxQ6lLrCvDATx2my6NXAAAAAElFTkSuQmCC',
  );
  archive.addFile(ArchiveFile('OEBPS/picture.png', picture.length, picture));
  return ZipEncoder().encode(archive);
}

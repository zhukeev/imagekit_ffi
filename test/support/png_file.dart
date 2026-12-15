import 'dart:io';
import 'dart:typed_data';

int _crc32(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c ^= b;
    for (var k = 0; k < 8; k++) {
      c = c.isOdd ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
  }
  return c ^ 0xFFFFFFFF;
}

List<int> _be32(int v) => [
  v >> 24 & 0xFF,
  v >> 16 & 0xFF,
  v >> 8 & 0xFF,
  v & 0xFF,
];

/// One PNG chunk: length, type, data, CRC.
List<int> pngChunk(String type, List<int> data) {
  final body = [...type.codeUnits, ...data];
  return [..._be32(data.length), ...body, ..._be32(_crc32(body))];
}

/// A PNG of [colorType] built by hand, for files the encoder under test
/// never writes. [samples] holds the bytes of each of the [w] × [h] pixels
/// (two per channel, high byte first, when [bitDepth] is 16); [extra] goes
/// between IHDR and IDAT (PLTE, tRNS, gAMA).
///
/// The header declares [declaredWidth] × [declaredHeight], which default to
/// the real size. Anything else makes a header that promises more pixels
/// than the file holds.
Uint8List pngFile(
  int w,
  int h,
  int colorType,
  List<List<int>> samples, {
  List<int> extra = const [],
  int bitDepth = 8,
  int? declaredWidth,
  int? declaredHeight,
}) {
  final rows = [
    for (var y = 0; y < h; y++) ...[
      0, // filter: none
      for (var x = 0; x < w; x++) ...samples[y * w + x],
    ],
  ];
  return Uint8List.fromList([
    ...[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
    ...pngChunk('IHDR', [
      ..._be32(declaredWidth ?? w),
      ..._be32(declaredHeight ?? h),
      bitDepth,
      colorType,
      0,
      0,
      0,
    ]),
    ...extra,
    ...pngChunk('IDAT', zlib.encode(rows)),
    ...pngChunk('IEND', const []),
  ]);
}

/// The chunks of [png] in file order, as (type, data).
List<(String, Uint8List)> pngChunks(Uint8List png) {
  final chunks = <(String, Uint8List)>[];
  final view = ByteData.sublistView(png);
  for (var at = 8; at + 12 <= png.length;) {
    final length = view.getUint32(at);
    final type = String.fromCharCodes(png, at + 4, at + 8);
    chunks.add((type, Uint8List.sublistView(png, at + 8, at + 8 + length)));
    at += 12 + length;
  }
  return chunks;
}

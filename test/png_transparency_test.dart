import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/output_fill.dart';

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

List<int> _chunk(String type, List<int> data) {
  final body = [...type.codeUnits, ...data];
  return [..._be32(data.length), ...body, ..._be32(_crc32(body))];
}

/// An 8-bit PNG of [colorType] built by hand, for layouts the encoder under
/// test never writes. [samples] holds the bytes of each pixel; [extra] goes
/// between IHDR and IDAT (PLTE, tRNS).
Uint8List _png(
  int w,
  int h,
  int colorType,
  List<List<int>> samples, {
  List<int> extra = const [],
}) {
  final rows = [
    for (var y = 0; y < h; y++) ...[
      0, // filter: none
      for (var x = 0; x < w; x++) ...samples[y * w + x],
    ],
  ];
  return Uint8List.fromList([
    ...[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
    ..._chunk('IHDR', [..._be32(w), ..._be32(h), 8, colorType, 0, 0, 0]),
    ...extra,
    ..._chunk('IDAT', zlib.encode(rows)),
    ..._chunk('IEND', const []),
  ]);
}

/// RGBA → [pf], written independently of the library: colour is kept, alpha
/// is dropped by the formats that have none, X bytes are 255 and gray is
/// BT.601 luma.
Uint8List _convert(List<List<int>> rgba, PixelFormat pf) => Uint8List.fromList([
  for (final [r, g, b, a] in rgba)
    ...switch (pf) {
      PixelFormat.rgb => [r, g, b],
      PixelFormat.bgr => [b, g, r],
      PixelFormat.rgbx => [r, g, b, 255],
      PixelFormat.bgrx => [b, g, r, 255],
      PixelFormat.xbgr => [255, b, g, r],
      PixelFormat.xrgb => [255, r, g, b],
      PixelFormat.gray => [(77 * r + 150 * g + 29 * b + 128) >> 8],
      PixelFormat.rgba => [r, g, b, a],
      PixelFormat.bgra => [b, g, r, a],
      PixelFormat.abgr => [a, b, g, r],
      PixelFormat.argb => [a, r, g, b],
      PixelFormat.cmyk => throw UnsupportedError('cmyk'),
    },
]);

void main() {
  final png = PngKit();
  const w = 4, h = 2;
  const order = [0, 1, 2, 3, 3, 2, 1, 0];
  List<List<int>> image(List<List<int>> colours) => [
    for (final i in order) colours[i],
  ];

  // Opaque, fully transparent with colour underneath, and half transparent.
  const translucent = [
    [255, 0, 0, 255],
    [0, 255, 0, 0],
    [0, 0, 255, 128],
    [255, 255, 255, 128],
  ];
  const opaque = [
    [255, 0, 0, 255],
    [0, 255, 0, 255],
    [40, 80, 160, 255],
    [200, 100, 50, 255],
  ];
  const grayAlpha = [
    [200, 255],
    [100, 0],
    [50, 128],
    [255, 128],
  ];
  const grays = [0, 77, 128, 255];

  // Every way a PNG can hold these pixels, with the RGBA they stand for.
  final sources = <String, (Uint8List, List<List<int>>)>{
    'RGBA with transparency': (
      png.encode(Uint8List.fromList(image(translucent).flattened), w, h),
      image(translucent),
    ),
    'palette with tRNS': (
      _png(
        w,
        h,
        3,
        [
          for (final i in order) [i],
        ],
        extra: [
          ..._chunk('PLTE', [for (final c in translucent) ...c.take(3)]),
          ..._chunk('tRNS', [for (final c in translucent) c[3]]),
        ],
      ),
      image(translucent),
    ),
    'RGB with a transparent colour key': (
      _png(
        w,
        h,
        2,
        [for (final c in image(opaque)) c.sublist(0, 3)],
        // The key is green, as three 16-bit samples.
        extra: _chunk('tRNS', [0, 0, 0, 255, 0, 0]),
      ),
      [
        for (final c in image(opaque))
          [...c.take(3), c[0] == 0 && c[1] == 255 && c[2] == 0 ? 0 : 255],
      ],
    ),
    'gray with alpha': (
      _png(w, h, 4, image(grayAlpha)),
      [
        for (final [g, a] in image(grayAlpha)) [g, g, g, a],
      ],
    ),
    'opaque RGB': (
      png.encode(
        Uint8List.fromList([for (final c in image(opaque)) ...c.take(3)]),
        w,
        h,
        pixelFormat: PixelFormat.rgb,
      ),
      image(opaque),
    ),
    'opaque RGBA': (
      png.encode(Uint8List.fromList(image(opaque).flattened), w, h),
      image(opaque),
    ),
    'gray': (
      png.encode(
        Uint8List.fromList([for (final i in order) grays[i]]),
        w,
        h,
        pixelFormat: PixelFormat.gray,
      ),
      [
        for (final i in order) [grays[i], grays[i], grays[i], 255],
      ],
    ),
  };

  // A decoder may neither flatten transparency onto a background nor leave
  // "undrawn" pixels to whatever the output buffer held before: each pixel
  // keeps its colour, and only the formats with alpha report the alpha.
  for (final MapEntry(key: name, value: (bytes, rgba)) in sources.entries) {
    group('$name PNG', () {
      for (final pf in PixelFormat.values) {
        if (pf == PixelFormat.cmyk) continue;
        test('decodes to ${pf.name}', () {
          final (out, again) = underBothFills(
            () => png.decode(bytes, pixelFormat: pf),
          );
          expect(out, again, reason: 'depends on the old buffer contents');
          expect(out, _convert(rgba, pf));
        });
      }
    });
  }

  test('gray is BT.601 luma, not linear-light luminance', () {
    final red = png.encode(
      Uint8List.fromList([255, 0, 0]),
      1,
      1,
      pixelFormat: PixelFormat.rgb,
    );
    expect(png.decode(red, pixelFormat: PixelFormat.gray), [77]);
  });
}

extension on List<List<int>> {
  List<int> get flattened => [for (final e in this) ...e];
}

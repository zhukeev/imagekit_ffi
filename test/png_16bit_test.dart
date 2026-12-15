import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/png_file.dart';

/// A 2×2 16-bit PNG in which every pixel is [pixel] (two bytes per channel).
Uint8List _png16(
  int colorType,
  List<int> pixel, {
  List<int> extra = const [],
}) =>
    pngFile(2, 2, colorType, List.filled(4, pixel), bitDepth: 16, extra: extra);

List<int> _gama(double gamma) {
  final v = (gamma * 100000).round();
  return pngChunk('gAMA', [
    v >> 24 & 0xFF,
    v >> 16 & 0xFF,
    v >> 8 & 0xFF,
    v & 0xFF,
  ]);
}

void main() {
  final png = PngKit();
  // 0x8080 is 128 × 257: exactly 128 of 255 when brought down to 8 bits.
  const half = [0x80, 0x80];

  // Such a file says nothing about how its samples are encoded. Browsers and
  // most decoders take them as sRGB, so 16 bits come down to 8 unchanged.
  test('16 bits without gamma information keep their values', () {
    expect(
      png.decode(_png16(0, half), pixelFormat: PixelFormat.gray),
      List.filled(4, 0x80),
    );
    expect(
      png.decode(
        _png16(2, [0x80, 0x80, 0x40, 0x40, 0xC0, 0xC0]),
        pixelFormat: PixelFormat.rgb,
      ),
      [
        for (var i = 0; i < 4; i++) ...[0x80, 0x40, 0xC0],
      ],
    );
    expect(
      png.decode(_png16(6, [0x80, 0x80, 0x40, 0x40, 0xC0, 0xC0, 0x80, 0x80])),
      [
        for (var i = 0; i < 4; i++) ...[0x80, 0x40, 0xC0, 0x80],
      ],
    );
  });

  test('16 bits tagged as sRGB keep their values', () {
    for (final extra in [
      pngChunk('sRGB', const [0]),
      _gama(1 / 2.2),
    ]) {
      expect(
        png.decode(
          _png16(0, half, extra: extra),
          pixelFormat: PixelFormat.gray,
        ),
        List.filled(4, 0x80),
      );
    }
  });

  test('16 bits tagged as linear light are converted to sRGB', () {
    // Half of full linear light is about 188 in sRGB.
    final gray = png.decode(
      _png16(0, half, extra: _gama(1)),
      pixelFormat: PixelFormat.gray,
    );
    expect(gray, everyElement(closeTo(188, 2)));
  });

  test('transform reads 16 bits the same way', () {
    final rotated = png.transform(_png16(0, half), op: TransformOp.rot180);
    expect(
      png.decode(rotated, pixelFormat: PixelFormat.gray),
      List.filled(4, 0x80),
    );
  });
}

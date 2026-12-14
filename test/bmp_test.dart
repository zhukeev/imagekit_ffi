import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/conformance.dart';

/// Builds a BMP with a BITMAPINFOHEADER (or core header when [core]).
Uint8List _bmp({
  required int w,
  required int h,
  required int bpp,
  int compression = 0,
  List<int> masks = const [],
  List<List<int>> palette = const [], // [b, g, r]
  required List<int> data,
  bool core = false,
}) {
  final hsize = core ? 12 : 40;
  final palEntry = core ? 3 : 4;
  final offset = 14 + hsize + masks.length * 4 + palette.length * palEntry;
  final b = BytesBuilder();
  void u16(int v) => b.add([v & 255, v >> 8 & 255]);
  void u32(int v) =>
      b.add([v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255]);
  b.add('BM'.codeUnits);
  u32(offset + data.length);
  u32(0);
  u32(offset);
  u32(hsize);
  if (core) {
    u16(w);
    u16(h);
    u16(1);
    u16(bpp);
  } else {
    u32(w);
    u32(h);
    u16(1);
    u16(bpp);
    u32(compression);
    u32(data.length);
    u32(2835);
    u32(2835);
    u32(palette.length);
    u32(0);
  }
  masks.forEach(u32);
  for (final c in palette) {
    b.add(c);
    if (!core) b.addByte(0);
  }
  b.add(data);
  return b.toBytes();
}

void main() {
  codecConformance('bmp', BmpCodec.new);

  final bmp = BmpCodec();

  test('reports a version', () => expect(bmp.versionString(), isNotEmpty));

  group('matches Pillow on', () {
    for (final name in ['rgb24', 'rgba32', 'pal8', 'gray8', 'mono1']) {
      test(name, () {
        final file = File('test/fixtures/bmp/$name.bmp').readAsBytesSync();
        final expected = File('test/fixtures/bmp/$name.rgba').readAsBytesSync();
        final header = bmp.getHeader(file);
        expect((header.width, header.height), (37, 23));
        final got = bmp.decode(file);
        if (name == 'rgba32') {
          // Pillow ignores alpha in 32-bit BI_RGB; we keep it (like
          // browsers do), so compare colour channels only.
          for (var i = 0; i < got.length; i++) {
            if (i % 4 != 3) expect(got[i], expected[i], reason: 'byte $i');
          }
          expect(got.where((v) => v != 255).isNotEmpty, isTrue);
        } else {
          expect(got, expected);
        }
      });
    }
  });

  test('RLE8 with runs, absolute mode, delta and end-of-line', () {
    // 4×2, palette: 0 black, 1 red, 2 green, 3 blue. Bottom-up.
    final data = [
      2, 1, 1, 2, 1, 3, // row 0 (bottom): red ×2, green, blue (runs)
      0, 0, // end of line
      0, 2, 1, 0, // delta +1 x: pixel 0 stays index 0
      0, 3, 2, 2, 2, 0, // absolute run of 3 greens, padded to 16 bits
      0, 1, // end of bitmap
    ];
    final file = _bmp(
      w: 4,
      h: 2,
      bpp: 8,
      compression: 1,
      palette: [
        [0, 0, 0],
        [0, 0, 255],
        [0, 255, 0],
        [255, 0, 0],
      ],
      data: data,
    );
    final px = bmp.decode(file, pixelFormat: PixelFormat.rgb);
    // Top row (file row 1): black, green, green, green.
    expect(px.sublist(0, 12), [0, 0, 0, 0, 255, 0, 0, 255, 0, 0, 255, 0]);
    // Bottom row (file row 0): red, red, green, blue.
    expect(px.sublist(12), [255, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255]);
  });

  test('RLE4', () {
    // 3×1: run of 3 alternating indices 1,2,1.
    final file = _bmp(
      w: 3,
      h: 1,
      bpp: 4,
      compression: 2,
      palette: [
        [0, 0, 0],
        [0, 0, 255],
        [255, 0, 0],
      ],
      data: [3, 0x12, 0, 1],
    );
    expect(bmp.decode(file, pixelFormat: PixelFormat.rgb), [
      255, 0, 0, 0, 0, 255, 255, 0, 0, //
    ]);
  });

  test('16-bit RGB565 bit fields', () {
    // 2×1: pure red (0xF800), pure blue (0x001F); row padded to 4 bytes.
    final file = _bmp(
      w: 2,
      h: 1,
      bpp: 16,
      compression: 3,
      masks: [0xF800, 0x07E0, 0x001F],
      data: [0x00, 0xF8, 0x1F, 0x00],
    );
    expect(bmp.decode(file, pixelFormat: PixelFormat.rgb), [
      255, 0, 0, 0, 0, 255, //
    ]);
  });

  test('OS/2 core header, 24-bit', () {
    final file = _bmp(w: 1, h: 1, bpp: 24, core: true, data: [10, 20, 30, 0]);
    expect(bmp.decode(file, pixelFormat: PixelFormat.rgb), [30, 20, 10]);
  });

  test('top-down (negative height)', () {
    // 1×2 top-down: first stored row is the top one.
    final file = _bmp(w: 1, h: -2, bpp: 24, data: [0, 0, 255, 0, 255, 0, 0, 0]);
    expect(bmp.getHeader(file).height, 2);
    expect(bmp.decode(file, pixelFormat: PixelFormat.rgb), [
      255,
      0,
      0,
      0,
      0,
      255,
    ]);
  });

  group('encode round-trip', () {
    final rgba = File('test/fixtures/bmp/rgba32.rgba').readAsBytesSync();
    const w = 37, h = 23;

    test('RGBA keeps alpha (32-bit V5)', () {
      final out = bmp.encode(rgba, w, h);
      expect(out[28], 32); // bit depth
      expect(bmp.decode(out), rgba);
    });

    test('RGB is 24-bit', () {
      final rgb = bmp.decode(
        bmp.encode(rgba, w, h),
        pixelFormat: PixelFormat.rgb,
      );
      final out = bmp.encode(rgb, w, h, pixelFormat: PixelFormat.rgb);
      expect(out[28], 24);
      expect(bmp.decode(out, pixelFormat: PixelFormat.rgb), rgb);
    });

    test('GRAY is 8-bit palette', () {
      final gray = bmp.decode(
        bmp.encode(rgba, w, h),
        pixelFormat: PixelFormat.gray,
      );
      final out = bmp.encode(gray, w, h, pixelFormat: PixelFormat.gray);
      expect(out[28], 8);
      expect(bmp.decode(out, pixelFormat: PixelFormat.gray), gray);
    });

    test('every pixel format', () {
      for (final pf in PixelFormat.values.where((f) => f != PixelFormat.cmyk)) {
        final px = bmp.decode(bmp.encode(rgba, w, h), pixelFormat: pf);
        expect(px.length, w * h * pf.bytesPerPixel, reason: '$pf');
        final again = bmp.decode(
          bmp.encode(px, w, h, pixelFormat: pf),
          pixelFormat: pf,
        );
        expect(again, px, reason: '$pf');
      }
    });
  });

  test('transform: rotate 90 swaps dimensions', () {
    final file = File('test/fixtures/bmp/rgb24.bmp').readAsBytesSync();
    final rotated = bmp.transform(file, op: TransformOp.rot90);
    final hd = bmp.getHeader(rotated);
    expect((hd.width, hd.height), (23, 37));
  });

  group('rejects', () {
    test('non-BMP data', () {
      expect(
        () => bmp.getHeader(Uint8List.fromList(List.filled(64, 0))),
        throwsA(isA<BmpException>()),
      );
    });
    test('truncated pixel data', () {
      final file = File('test/fixtures/bmp/rgb24.bmp').readAsBytesSync();
      expect(
        () => bmp.decode(Uint8List.sublistView(file, 0, file.length - 100)),
        throwsA(isA<BmpException>()),
      );
    });
    test('absurd dimensions', () {
      final file = _bmp(w: 1 << 20, h: 1 << 20, bpp: 24, data: [0, 0, 0, 0]);
      expect(() => bmp.getHeader(file), throwsA(isA<BmpException>()));
    });
  });
}

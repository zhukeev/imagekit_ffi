import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/png_file.dart';

/// xorshift32: the same numbers on every platform and SDK.
class _Noise {
  _Noise(this._s);
  int _s;

  int next() {
    _s ^= (_s << 13) & 0xFFFFFFFF;
    _s ^= _s >> 17;
    _s ^= (_s << 5) & 0xFFFFFFFF;
    return _s;
  }
}

Uint8List _rgba(int w, int h, List<int> Function(int x, int y) pixel) {
  final px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      px.setAll((y * w + x) * 4, pixel(x, y));
    }
  }
  return px;
}

/// Smooth shading under fine sensor-like noise: what a photograph looks
/// like to the row filters.
Uint8List _photo(int w, int h) {
  final noise = _Noise(1);
  return _rgba(w, h, (x, y) {
    final base = 40 + x * 90 ~/ w + y * 90 ~/ h;
    return [
      base + (noise.next() & 3),
      base + (noise.next() & 3),
      base + (noise.next() & 3),
      255,
    ];
  });
}

/// Four flat colours in 64-pixel blocks.
Uint8List _flat(int w, int h) => _rgba(w, h, (x, y) {
  final c = (x ~/ 64 + 2 * (y ~/ 64)) % 4;
  return [60 * c, 255 - 50 * c, 30 + 70 * c, 255];
});

/// Smooth shading with a different slope in every channel.
Uint8List _shading(int w, int h) => _rgba(
  w,
  h,
  (x, y) => [
    (x + y) * 255 ~/ (w + h - 2),
    (3 * x + y) * 255 ~/ (3 * w + h - 4),
    (x + 3 * y) * 255 ~/ (w + 3 * h - 4),
    255,
  ],
);

/// Sparse dark marks on white, as in a page of text.
Uint8List _marks(int w, int h) => _rgba(w, h, (x, y) {
  final on = (x * 7 + (y ~/ 3) * 13) % 11 < 3 && (x ~/ 5 + y ~/ 7) % 3 != 0;
  return on ? [20, 20, 30, 255] : [255, 255, 255, 255];
});

/// One 32-pixel tile of noise repeated across and down.
Uint8List _tiles(int w, int h) {
  final noise = _Noise(3);
  final tile = [for (var i = 0; i < 32 * 32 * 3; i++) noise.next() & 0xFF];
  return _rgba(w, h, (x, y) {
    final i = ((y % 32) * 32 + x % 32) * 3;
    return [tile[i], tile[i + 1], tile[i + 2], 255];
  });
}

/// Gray rows of noise that repeat every [period] rows: nothing to find
/// within a row or in the row above, everything [period] rows up.
Uint8List _repeatingRows(int w, int h, int period) {
  final noise = _Noise(7);
  final rows = [for (var i = 0; i < period * w; i++) noise.next() & 0xFF];
  return Uint8List.fromList([
    for (var y = 0; y < h; y++)
      ...rows.getRange(y % period * w, (y % period + 1) * w),
  ]);
}

/// Gray runs of 1 to 32 pixels of one value, with no regard to rows.
Uint8List _runs(int w, int h) {
  final noise = _Noise(11);
  final px = Uint8List(w * h);
  for (var i = 0; i < px.length;) {
    final end = i + 1 + (noise.next() & 31);
    final value = noise.next() & 0xFF;
    while (i < end && i < px.length) {
      px[i++] = value;
    }
  }
  return px;
}

Uint8List _dropAlpha(Uint8List rgba) => Uint8List.fromList([
  for (var i = 0; i < rgba.length; i += 4) ...rgba.getRange(i, i + 3),
]);

Uint8List _greenOnly(Uint8List rgba) =>
    Uint8List.fromList([for (var i = 1; i < rgba.length; i += 4) rgba[i]]);

bool _same(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  final png = PngKit();

  /// Which settings the default encode used: its output is byte for byte
  /// what one of these explicit settings gives.
  String chosen(
    Uint8List px,
    int w,
    int h, {
    PixelFormat pf = PixelFormat.rgba,
  }) {
    final auto = png.encode(px, w, h, pixelFormat: pf);
    Uint8List with_(int? level, PngStrategy strategy) => png.encode(
      px,
      w,
      h,
      pixelFormat: pf,
      compressionLevel: level,
      strategy: strategy,
    );
    final candidates = {
      'deflate 4': with_(4, PngStrategy.deflate),
      'deflate 6': with_(6, PngStrategy.deflate),
      'rle': with_(null, PngStrategy.rle),
      'huffman': with_(null, PngStrategy.huffman),
    };
    for (final MapEntry(key: name, value: bytes) in candidates.entries) {
      if (_same(auto, bytes)) return name;
    }
    return 'none of ${candidates.keys}';
  }

  group('settings chosen from the picture', () {
    test('a photograph is coded with Huffman codes alone', () {
      final px = _photo(256, 256);
      expect(chosen(px, 256, 256), 'huffman');
      // Smaller than zlib's default level as well as faster.
      final level6 = png.encode(px, 256, 256, compressionLevel: 6);
      expect(png.encode(px, 256, 256).length, lessThan(level6.length));
    });

    test('flat colour gets deflate at level 6', () {
      expect(chosen(_flat(256, 256), 256, 256), 'deflate 6');
    });

    test('level 6 where level 4 would cost size', () {
      Uint8List level4(Uint8List px, int w, int h) => png.encode(
        px,
        w,
        h,
        compressionLevel: 4,
        strategy: PngStrategy.deflate,
      );
      // Pairs of rows show nothing of this: the gain of level 6 comes from
      // rows further up.
      final shading = _shading(512, 512);
      expect(chosen(shading, 512, 512), 'deflate 6');
      expect(
        level4(shading, 512, 512).length,
        greaterThan(png.encode(shading, 512, 512).length * 1.25),
      );

      final marks = _marks(256, 256);
      expect(chosen(marks, 256, 256), 'deflate 6');
      expect(
        level4(marks, 256, 256).length,
        greaterThan(png.encode(marks, 256, 256).length * 2),
      );
    });

    test('level 4 where it costs next to nothing', () {
      final px = _tiles(256, 256);
      expect(chosen(px, 256, 256), 'deflate 4');
      final level6 = png.encode(px, 256, 256, compressionLevel: 6);
      expect(png.encode(px, 256, 256).length, lessThan(level6.length * 1.1));
    });

    test('rows that repeat further up keep deflate', () {
      // Pairs of neighbouring rows look like noise, where RLE is as good as
      // anything; only strips of consecutive rows show what deflate reuses.
      const w = 256, h = 512, gray = PixelFormat.gray;
      final px = _repeatingRows(w, h, 16);
      expect(chosen(px, w, h, pf: gray), startsWith('deflate'));
      final auto = png.encode(px, w, h, pixelFormat: gray);
      final rle = png.encode(
        px,
        w,
        h,
        pixelFormat: gray,
        strategy: PngStrategy.rle,
      );
      expect(auto.length * 10, lessThan(rle.length));
      expect(png.decode(auto, pixelFormat: gray), px);
    });

    test('short rows of a compressible picture keep deflate', () {
      // zlib looks back 32 KB: dozens of rows when a row is under 1 KB,
      // where the samples for the strategy see one or two. So RLE, smaller
      // here at either width, is taken only from 1 KB a row.
      const h = 256, gray = PixelFormat.gray;
      for (final w in [1022, 1023]) {
        final px = _runs(w, h);
        expect(
          png
              .encode(px, w, h, pixelFormat: gray, strategy: PngStrategy.rle)
              .length,
          lessThan(
            png
                .encode(
                  px,
                  w,
                  h,
                  pixelFormat: gray,
                  compressionLevel: 4,
                  strategy: PngStrategy.deflate,
                )
                .length,
          ),
          reason: 'width $w',
        );
      }
      expect(chosen(_runs(1022, h), 1022, h, pf: gray), 'deflate 4');
      expect(chosen(_runs(1023, h), 1023, h, pf: gray), 'rle');
    });

    test('a picture under 128 pixels on a side is not sampled', () {
      expect(chosen(_photo(127, 300), 127, 300), 'deflate 6');
      expect(chosen(_photo(300, 127), 300, 127), 'deflate 6');
      expect(chosen(_photo(128, 128), 128, 128), 'huffman');
    });

    test('other pixel formats are sampled the same way', () {
      final rgba = _photo(256, 256);
      final rgb = _dropAlpha(rgba);
      final gray = _greenOnly(rgba);
      expect(
        chosen(rgb, 256, 256, pf: PixelFormat.rgb),
        anyOf('huffman', 'rle'),
      );
      expect(
        chosen(gray, 256, 256, pf: PixelFormat.gray),
        anyOf('huffman', 'rle'),
      );
      expect(
        png.decode(
          png.encode(rgb, 256, 256, pixelFormat: PixelFormat.rgb),
          pixelFormat: PixelFormat.rgb,
        ),
        rgb,
      );
      expect(
        png.decode(
          png.encode(gray, 256, 256, pixelFormat: PixelFormat.gray),
          pixelFormat: PixelFormat.gray,
        ),
        gray,
      );
    });

    test('padded rows give the same file as tight ones', () {
      // Noise between the rows, as wide as a row: sampling at the wrong
      // stride would take it for the picture.
      const w = 256, h = 192, pitch = 2 * w * 4;
      final noise = _Noise(5);
      for (final tight in [_flat(w, h), _photo(w, h)]) {
        final padded = Uint8List(pitch * h);
        for (var i = 0; i < padded.length; i++) {
          padded[i] = noise.next() & 0xFF;
        }
        for (var y = 0; y < h; y++) {
          padded.setRange(y * pitch, y * pitch + w * 4, tight, y * w * 4);
        }
        expect(
          png.encode(padded, w, h, pitchBytes: pitch),
          png.encode(tight, w, h),
        );
      }
    });

    test('every choice decodes to the same pixels', () {
      final pictures = {
        'photo': _photo(256, 256),
        'flat': _flat(256, 256),
        'shading': _shading(256, 256),
        'marks': _marks(256, 256),
        'tiles': _tiles(256, 256),
      };
      for (final MapEntry(key: name, value: px) in pictures.entries) {
        expect(png.decode(png.encode(px, 256, 256)), px, reason: name);
      }
    });
  });

  group('explicit settings', () {
    final px = _photo(160, 144);
    const w = 160, h = 144;

    test('a level on its own is written as libpng writes it', () {
      // libpng's default strategy: filtered when rows are filtered, plain
      // deflate when they are not. Nothing is chosen from the picture.
      for (final level in [1, 4, 6, 9]) {
        expect(
          png.encode(px, w, h, compressionLevel: level),
          png.encode(
            px,
            w,
            h,
            compressionLevel: level,
            strategy: PngStrategy.filtered,
          ),
          reason: 'level $level, adaptive filters',
        );
        expect(
          png.encode(
            px,
            w,
            h,
            compressionLevel: level,
            filters: PngFilters.none,
          ),
          png.encode(
            px,
            w,
            h,
            compressionLevel: level,
            filters: PngFilters.none,
            strategy: PngStrategy.deflate,
          ),
          reason: 'level $level, no filters',
        );
      }
    });

    test('every strategy is lossless at every level', () {
      for (final strategy in PngStrategy.values) {
        for (final level in [null, 0, 1, 4, 9]) {
          final encoded = png.encode(
            px,
            w,
            h,
            compressionLevel: level,
            strategy: strategy,
          );
          expect(png.decode(encoded), px, reason: '$strategy level $level');
        }
      }
    });

    test('rle and huffman give one size whatever the level', () {
      for (final strategy in [PngStrategy.rle, PngStrategy.huffman]) {
        final sizes = {
          for (final level in [null, 1, 4, 9])
            png
                .encode(px, w, h, compressionLevel: level, strategy: strategy)
                .length,
        };
        expect(sizes, hasLength(1), reason: '$strategy');
      }
      // The two are different coders: runs are what flat colour is made of.
      final flat = _flat(w, h);
      expect(
        png.encode(flat, w, h, strategy: PngStrategy.rle).length * 10,
        lessThan(png.encode(flat, w, h, strategy: PngStrategy.huffman).length),
      );
    });

    test('filtered differs from deflate from level 4 up', () {
      Uint8List at(int level, PngStrategy strategy) =>
          png.encode(px, w, h, compressionLevel: level, strategy: strategy);
      for (final level in [1, 2, 3]) {
        expect(
          at(level, PngStrategy.filtered),
          at(level, PngStrategy.deflate),
          reason: 'level $level',
        );
      }
      expect(at(4, PngStrategy.filtered), isNot(at(4, PngStrategy.deflate)));
    });

    test('level 0 stores the rows under any strategy', () {
      for (final strategy in PngStrategy.values) {
        final stored = png.encode(
          px,
          w,
          h,
          compressionLevel: 0,
          strategy: strategy,
        );
        expect(stored.length, greaterThan(px.length), reason: '$strategy');
      }
    });

    test('the level must be 0 to 9 or left out', () {
      expect(
        () => png.encode(px, w, h, compressionLevel: -1),
        throwsRangeError,
      );
      expect(
        () => png.encode(px, w, h, compressionLevel: 10),
        throwsRangeError,
      );
    });
  });

  group('transform', () {
    test('encodes once, as encode does by default, plus an sRGB chunk', () {
      for (final px in [_photo(256, 256), _flat(256, 256)]) {
        final encoded = png.encode(px, 256, 256);
        final out = png.transform(encoded);
        expect(png.decode(out), px);

        final srgb = pngChunks(out).where((c) => c.$1 == 'sRGB').toList();
        expect(srgb, hasLength(1));
        expect(srgb.single.$2, [0], reason: 'perceptual intent');
        // The same picture data as encode's, and nothing else added.
        expect(pngChunks(encoded).map((c) => c.$1), isNot(contains('sRGB')));
        expect(out.length, encoded.length + 13);
      }
    });
  });
}

import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/output_fill.dart';

/// Slow colour ramps: smooth enough that every sound way of shrinking the
/// picture gives nearly the same pixels.
Uint8List _ramp(int w, int h) {
  final px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      px[i] = 40 + x * 180 ~/ w;
      px[i + 1] = 220 - y * 160 ~/ h;
      px[i + 2] = 60 + (x + y) * 120 ~/ (w + h);
      px[i + 3] = 255;
    }
  }
  return px;
}

/// The largest difference between [scaled], decoded at 1/[n], and the mean
/// of the [n]×[n] block of [rgba] each of its pixels stands for. Blocks cut
/// short by the right or bottom edge are left out: what the decoder sees
/// there is the padding the encoder added.
int _largestDifference(Uint8List scaled, Uint8List rgba, int w, int h, int n) {
  final ow = (w + n - 1) ~/ n;
  var largest = 0;
  for (var oy = 0; (oy + 1) * n <= h; oy++) {
    for (var ox = 0; (ox + 1) * n <= w; ox++) {
      for (var c = 0; c < 3; c++) {
        var sum = 0;
        for (var y = oy * n; y < (oy + 1) * n; y++) {
          for (var x = ox * n; x < (ox + 1) * n; x++) {
            sum += rgba[(y * w + x) * 4 + c];
          }
        }
        final mean = (sum / (n * n)).round();
        final d = (scaled[(oy * ow + ox) * 4 + c] - mean).abs();
        if (d > largest) largest = d;
      }
    }
  }
  return largest;
}

void main() {
  final tj = TurboJpeg();

  group('JpegScale', () {
    test('divides a side and rounds up', () {
      expect([for (final s in JpegScale.values) s.scaled(17)], [17, 9, 5, 3]);
      expect([for (final s in JpegScale.values) s.scaled(16)], [16, 8, 4, 2]);
      expect([for (final s in JpegScale.values) s.scaled(1)], [1, 1, 1, 1]);
    });

    test('atLeast is the strongest reduction that covers the wanted size', () {
      JpegScale pick({int minWidth = 1, int minHeight = 1}) =>
          JpegScale.atLeast(
            4000,
            3000,
            minWidth: minWidth,
            minHeight: minHeight,
          );
      expect(pick(), JpegScale.eighth);
      expect(pick(minWidth: 500), JpegScale.eighth);
      expect(pick(minWidth: 501), JpegScale.quarter);
      expect(pick(minWidth: 1000), JpegScale.quarter);
      expect(pick(minWidth: 1001), JpegScale.half);
      expect(pick(minWidth: 2001), JpegScale.full);
      expect(pick(minHeight: 376), JpegScale.quarter);
      expect(pick(minWidth: 500, minHeight: 751), JpegScale.half);
      expect(pick(minWidth: 9000), JpegScale.full);
    });
  });

  group('decodeScaled', () {
    // Odd and even sizes, under one 8×8 block and over several MCUs.
    const sizes = [(1, 1), (7, 5), (17, 9), (37, 23), (64, 48), (100, 75)];

    for (final (w, h) in sizes) {
      final source = _ramp(w, h);
      for (final subsampling in [Subsampling.s444, Subsampling.y420]) {
        test('${w}x$h ${subsampling.name} at every scale', () {
          final jpeg = tj.encode(
            source,
            w,
            h,
            subsampling: subsampling,
            quality: 95,
          );
          for (final scale in JpegScale.values) {
            final (a, b) = underBothFills(
              () => tj.decodeScaled(jpeg, scale: scale),
            );
            expect((a.width, a.height), (scale.scaled(w), scale.scaled(h)));
            expect(a.pixels.length, a.width * a.height * 4);
            // Every byte of the output is written.
            expect(a.pixels, b.pixels, reason: '$scale');
            // And it is the picture, shrunk.
            if (scale == JpegScale.full) continue;
            expect(
              _largestDifference(a.pixels, source, w, h, scale.denominator),
              lessThanOrEqualTo(6),
              reason: '$scale',
            );
          }
        });
      }
    }

    test('full size is what decode gives', () {
      final jpeg = tj.encode(_ramp(37, 23), 37, 23);
      final scaled = tj.decodeScaled(jpeg, scale: JpegScale.full);
      expect((scaled.width, scaled.height), (37, 23));
      expect(scaled.pixels, tj.decode(jpeg));
    });

    test('other pixel formats', () {
      final jpeg = tj.encode(_ramp(64, 48), 64, 48, quality: 95);
      const scale = JpegScale.quarter;
      final rgba = tj.decodeScaled(jpeg, scale: scale).pixels;
      final rgb = tj.decodeScaled(
        jpeg,
        scale: scale,
        pixelFormat: PixelFormat.rgb,
      );
      final gray = tj.decodeScaled(
        jpeg,
        scale: scale,
        pixelFormat: PixelFormat.gray,
      );
      expect((rgb.width, rgb.height), (16, 12));
      expect(rgb.pixels, [
        for (var i = 0; i < rgba.length; i += 4) ...rgba.getRange(i, i + 3),
      ]);
      expect(gray.pixels.length, 16 * 12);
    });

    test('a grayscale JPEG', () {
      final source = Uint8List.fromList([
        for (var i = 0; i < 40 * 24; i++) 30 + i % 40 * 4,
      ]);
      final jpeg = tj.encode(
        source,
        40,
        24,
        pixelFormat: PixelFormat.gray,
        quality: 95,
      );
      final half = tj.decodeScaled(
        jpeg,
        scale: JpegScale.half,
        pixelFormat: PixelFormat.gray,
      );
      expect((half.width, half.height), (20, 12));
      expect(half.pixels.length, 20 * 12);
    });

    test('a damaged file throws', () {
      expect(
        () => tj.decodeScaled(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0x00, 0x01]),
          scale: JpegScale.half,
        ),
        throwsA(isA<TurboJpegException>()),
      );
    });
  });
}

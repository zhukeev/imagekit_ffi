import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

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

/// Smooth shading under noise: what a photograph looks like to an encoder.
Uint8List _photo(int w, int h, {int seed = 1}) {
  final noise = _Noise(seed);
  return _rgba(w, h, (x, y) {
    final base = 40 + x * 90 ~/ w + y * 90 ~/ h;
    return [
      base + (noise.next() & 15),
      base + (noise.next() & 15),
      base + (noise.next() & 15),
      255,
    ];
  });
}

/// Discs and bars over a gradient, with a little noise.
Uint8List _scene(int w, int h, {int shift = 0}) {
  final noise = _Noise(9);
  return _rgba(w, h, (x, y) {
    final n = noise.next() & 7;
    final dx = x - w ~/ 3 - shift, dy = y - h ~/ 2;
    if (dx * dx + dy * dy < (h ~/ 3) * (h ~/ 3)) {
      return [200 + n, 60 + y % 40 + n, 40 + n, 255];
    }
    if ((x ~/ 6) % 5 == 0 && y > h ~/ 4) {
      return [30 + n, 30 + n, 120 + x % 50 + n, 255];
    }
    return [
      60 + x * 120 ~/ w + n,
      90 + y * 100 ~/ h + n,
      150 - x * 60 ~/ w + n,
      255,
    ];
  });
}

/// Thin red marks on white, as red text: the detail is in the colour,
/// which lossy WebP stores at half resolution.
Uint8List _redText(int w, int h) => _rgba(w, h, (x, y) {
  final on = (x * 7 + (y ~/ 3) * 13) % 11 < 3 && (x ~/ 5 + y ~/ 7) % 3 != 0;
  return on ? [220, 30, 30, 255] : [240, 240, 240, 255];
});

/// Mean absolute difference of the colour channels.
double _error(Uint8List a, Uint8List b) {
  var sum = 0;
  for (var i = 0; i < a.length; i += 4) {
    for (var c = 0; c < 3; c++) {
      sum += (a[i + c] - b[i + c]).abs();
    }
  }
  return sum / (a.length ~/ 4 * 3);
}

int _largestDifference(Uint8List a, Uint8List b) {
  var largest = 0;
  for (var i = 0; i < a.length; i++) {
    final d = (a[i] - b[i]).abs();
    if (d > largest) largest = d;
  }
  return largest;
}

void main() {
  const w = 128, h = 96;
  final photo = _photo(w, h);
  const sw = 160, sh = 120;
  final scene = _scene(sw, sh);

  group('method', () {
    test('trades time for size in a lossy file', () {
      final files = [
        for (final method in [0, 2, 4, 6])
          WebpKit(method: method).encode(scene, sw, sh, quality: 75),
      ];
      expect({for (final f in files) f.length}, hasLength(4));
      expect(files.first.length, greaterThan(files.last.length * 1.15));
    });

    test('4 is the default', () {
      expect(WebpKit().method, 4);
      expect(
        WebpKit().encode(photo, w, h),
        WebpKit(method: 4).encode(photo, w, h),
      );
    });

    test('applies to a lossless file, which stays exact', () {
      Uint8List encode(int method) => WebpKit(
        method: method,
      ).encode(scene, sw, sh, subsampling: Subsampling.s444);
      expect(encode(0).length, greaterThan(encode(4).length * 1.2));
      for (final method in [0, 6]) {
        expect(WebpKit().decode(encode(method)), scene, reason: '$method');
      }
    });

    test('must be 0 to 6', () {
      expect(() => WebpKit(method: -1), throwsRangeError);
      expect(() => WebpKit(method: 7), throwsRangeError);
    });
  });

  group('sharpYuv', () {
    final lines = _redText(w, h);

    test('keeps thin coloured marks closer to the source', () {
      final plain = WebpKit().encode(lines, w, h, quality: 90);
      final sharp = WebpKit(sharpYuv: true).encode(lines, w, h, quality: 90);
      expect(sharp, isNot(plain));
      final decode = WebpKit().decode;
      expect(
        _error(decode(sharp), lines),
        lessThan(_error(decode(plain), lines) * 0.92),
      );
    });

    test('does not touch a lossless file', () {
      const lossless = Subsampling.s444;
      expect(
        WebpKit(sharpYuv: true).encode(lines, w, h, subsampling: lossless),
        WebpKit().encode(lines, w, h, subsampling: lossless),
      );
    });
  });

  group('lossless', () {
    final decode = WebpKit().decode;

    test('left out, follows the subsampling', () {
      expect(WebpKit().lossless, isNull);
      expect(
        WebpKit().encode(photo, w, h, subsampling: Subsampling.s444),
        WebpKit(lossless: true).encode(photo, w, h),
      );
      expect(
        WebpKit().encode(photo, w, h),
        WebpKit(
          lossless: false,
        ).encode(photo, w, h, subsampling: Subsampling.s444),
      );
    });

    test('true is exact under any subsampling', () {
      for (final subsampling in [Subsampling.y420, Subsampling.s422]) {
        final encoded = WebpKit(
          lossless: true,
        ).encode(photo, w, h, subsampling: subsampling, quality: 10);
        expect(decode(encoded), photo, reason: '$subsampling');
      }
    });

    test('false is lossy under 4:4:4 too', () {
      final lossy = WebpKit(
        lossless: false,
      ).encode(photo, w, h, subsampling: Subsampling.s444);
      expect(decode(lossy), isNot(photo));
      expect(
        lossy.length,
        lessThan(WebpKit(lossless: true).encode(photo, w, h).length ~/ 2),
      );
    });
  });

  group('nearLossless', () {
    final decode = WebpKit().decode;
    final exact = WebpKit(lossless: true).encode(photo, w, h);

    test('100 is the default and exact', () {
      expect(WebpKit().nearLossless, 100);
      expect(
        WebpKit(lossless: true, nearLossless: 100).encode(photo, w, h),
        exact,
      );
      expect(decode(exact), photo);
    });

    test('lower values shrink a noisy picture within a known error', () {
      // The largest change to any sample that each level allows.
      const allowed = {80: 1, 60: 2, 40: 4, 20: 8, 0: 16};
      var previous = exact.length;
      for (final MapEntry(key: level, value: limit) in allowed.entries) {
        final encoded = WebpKit(
          lossless: true,
          nearLossless: level,
        ).encode(photo, w, h);
        expect(encoded.length, lessThan(exact.length), reason: 'level $level');
        expect(
          encoded.length,
          lessThanOrEqualTo(previous),
          reason: 'level $level',
        );
        previous = encoded.length;
        final largest = _largestDifference(decode(encoded), photo);
        expect(largest, inInclusiveRange(1, limit), reason: 'level $level');
      }
      expect(previous, lessThan(exact.length ~/ 2));
    });

    test('alpha is kept', () {
      final px = Uint8List.fromList(photo);
      for (var i = 3; i < px.length; i += 4) {
        px[i] = i % 7 == 3 ? 0 : (i % 5 == 3 ? 128 : 255);
      }
      final out = decode(
        WebpKit(lossless: true, nearLossless: 40).encode(px, w, h),
      );
      for (var i = 3; i < px.length; i += 4) {
        if (px[i] != 128) expect(out[i], px[i], reason: 'alpha at $i');
      }
    });

    test('does not touch a lossy file', () {
      expect(
        WebpKit(nearLossless: 40).encode(photo, w, h),
        WebpKit().encode(photo, w, h),
      );
    });

    test('must be 0 to 100', () {
      expect(() => WebpKit(nearLossless: -1), throwsRangeError);
      expect(() => WebpKit(nearLossless: 101), throwsRangeError);
    });
  });

  group('animation', () {
    ImageAnimation animationOf(Uint8List Function(int frame) frame) =>
        ImageAnimation(
          width: w,
          height: h,
          frames: [
            for (var i = 0; i < 3; i++)
              AnimationFrame(frame(i), const Duration(milliseconds: 40)),
          ],
        );

    test('method trades time for size', () {
      final animation = animationOf((i) => _scene(w, h, shift: 9 * i));
      expect(
        WebpKit(method: 0).encodeAnimation(animation, quality: 75).length,
        greaterThan(
          WebpKit(method: 6).encodeAnimation(animation, quality: 75).length *
              1.15,
        ),
      );
    });

    test('sharpYuv acts on lossy frames only', () {
      final lines = _redText(w, h);
      final animation = animationOf(
        (i) => i == 0 ? lines : _scene(w, h, shift: 9 * i),
      );
      final plain = WebpKit(), sharp = WebpKit(sharpYuv: true);
      Uint8List firstFrame(Uint8List encoded) =>
          plain.decodeAnimation(encoded).frames.first.rgba;

      final lossy = sharp.encodeAnimation(animation, quality: 90);
      final lossyPlain = plain.encodeAnimation(animation, quality: 90);
      expect(lossy, isNot(lossyPlain));
      expect(
        _error(firstFrame(lossy), lines),
        lessThan(_error(firstFrame(lossyPlain), lines) * 0.92),
      );

      expect(
        sharp.encodeAnimation(animation, lossless: true),
        plain.encodeAnimation(animation, lossless: true),
      );
    });
  });

  group('transform', () {
    test('re-encodes a lossy file with the codec settings', () {
      final lines = _redText(w, h);
      final source = WebpKit().encode(lines, w, h, quality: 95);
      final plain = WebpKit().transform(source, op: TransformOp.hflip);
      expect(
        WebpKit(method: 0).transform(source, op: TransformOp.hflip).length,
        greaterThan(
          WebpKit(method: 6).transform(source, op: TransformOp.hflip).length,
        ),
      );
      expect(
        WebpKit(sharpYuv: true).transform(source, op: TransformOp.hflip),
        isNot(plain),
      );
    });

    test('keeps a lossless file exact under any settings', () {
      final source = WebpKit(lossless: true).encode(photo, w, h);
      for (final codec in [
        WebpKit(method: 0),
        WebpKit(sharpYuv: true),
        WebpKit(nearLossless: 0),
      ]) {
        expect(WebpKit().decode(codec.transform(source)), photo);
      }
    });
  });
}

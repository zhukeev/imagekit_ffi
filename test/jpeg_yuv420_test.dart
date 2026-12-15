import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/output_fill.dart';

typedef _Planes = ({Uint8List y, Uint8List u, Uint8List v});

/// Odd and even sizes, down to a single pixel and up past one MCU.
const _sizes = [
  (1, 1),
  (2, 3),
  (3, 2),
  (5, 5),
  (15, 16),
  (16, 15),
  (37, 23),
  (64, 48),
];

/// Slow colour ramps. The chroma changes so gradually that every way of
/// subsampling it comes down to nearly the same 4:2:0 planes.
Uint8List _ramp(int w, int h) {
  final px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      px[i] = 60 + 2 * x;
      px[i + 1] = 200 - 2 * y;
      px[i + 2] = 90 + x + y;
      px[i + 3] = 255;
    }
  }
  return px;
}

/// The I420 planes of [rgba], worked out here from the JFIF definition:
/// full-range BT.601, and one chroma sample for each 2×2 block of pixels
/// (an odd edge leaves a block one pixel wide or high).
_Planes _i420(Uint8List rgba, int w, int h) {
  final cw = (w + 1) ~/ 2, ch = (h + 1) ~/ 2;
  final y = Uint8List(w * h), u = Uint8List(cw * ch), v = Uint8List(cw * ch);
  for (var j = 0; j < ch; j++) {
    for (var i = 0; i < cw; i++) {
      var cb = 0.0, cr = 0.0, n = 0;
      for (var yy = 2 * j; yy < h && yy < 2 * j + 2; yy++) {
        for (var xx = 2 * i; xx < w && xx < 2 * i + 2; xx++) {
          final p = (yy * w + xx) * 4;
          final r = rgba[p], g = rgba[p + 1], b = rgba[p + 2];
          y[yy * w + xx] = (0.299 * r + 0.587 * g + 0.114 * b).round();
          cb += 128 - 0.168736 * r - 0.331264 * g + 0.5 * b;
          cr += 128 + 0.5 * r - 0.418688 * g - 0.081312 * b;
          n++;
        }
      }
      u[j * cw + i] = (cb / n).round();
      v[j * cw + i] = (cr / n).round();
    }
  }
  return (y: y, u: u, v: v);
}

/// Fails unless every sample of [got] is within [tolerance] of [want].
void _expectNear(Uint8List got, Uint8List want, int tolerance, String what) {
  expect(got.length, want.length, reason: what);
  for (var i = 0; i < got.length; i++) {
    if ((got[i] - want[i]).abs() > tolerance) {
      fail('$what: sample $i is ${got[i]}, want ${want[i]} ± $tolerance');
    }
  }
}

/// A native copy of [plane] with [stride] bytes per row, embedded in memory
/// that otherwise holds [surround]: the row padding, and a margin after the
/// last row.
ffi.Pointer<ffi.Uint8> _nativePlane(
  Uint8List plane,
  int width,
  int height,
  int stride,
  int surround,
) {
  final len = stride * height + 2 * stride + 64;
  final p = malloc<ffi.Uint8>(len);
  final view = p.asTypedList(len)..fillRange(0, len, surround);
  for (var r = 0; r < height; r++) {
    view.setRange(r * stride, r * stride + width, plane, r * width);
  }
  return p;
}

void main() {
  final tj = TurboJpeg();
  // The accurate DCT gives the same samples on every platform.
  const flags = Flags.accurateDct;

  group('TurboJpeg.decodeToYuv420', () {
    for (final ss in Subsampling.values) {
      test('gives tight 4:2:0 planes for a JPEG stored as ${ss.name}', () {
        for (final (w, h) in _sizes) {
          final what = '${ss.name} $w×$h';
          final rgba = _ramp(w, h);
          final jpeg = tj.encode(
            rgba,
            w,
            h,
            subsampling: ss,
            quality: 100,
            flags: flags,
          );
          expect(tj.getHeader(jpeg).subsampling, ss, reason: what);

          // Every plane is written in full, and nothing after it.
          final (planes, again) = underBothFills(
            () => tj.decodeToYuv420(jpeg, flags: flags),
          );
          expect(planes.y, again.y, reason: '$what Y');
          expect(planes.u, again.u, reason: '$what U');
          expect(planes.v, again.v, reason: '$what V');

          final (ySize, uSize, vSize) = tj.yuv420PlaneSizes(w, h);
          expect(
            (planes.y.length, planes.u.length, planes.v.length),
            (ySize, uSize, vSize),
            reason: what,
          );

          // Luma is the JPEG's own, whatever happens to the chroma.
          expect(
            planes.y,
            tj.decode(jpeg, pixelFormat: PixelFormat.gray, flags: flags),
            reason: '$what Y',
          );

          final want = _i420(rgba, w, h);
          _expectNear(planes.y, want.y, 2, '$what Y');
          if (ss == Subsampling.gray) {
            expect(planes.u, everyElement(128), reason: '$what U');
            expect(planes.v, everyElement(128), reason: '$what V');
          } else {
            _expectNear(planes.u, want.u, 4, '$what U');
            _expectNear(planes.v, want.v, 4, '$what V');
          }
        }
      });
    }

    test('rejects a JPEG that holds neither YCbCr nor grayscale', () {
      final cmyk = tj.encode(
        Uint8List(8 * 8 * 4),
        8,
        8,
        pixelFormat: PixelFormat.cmyk,
      );
      expect(() => tj.decodeToYuv420(cmyk), throwsA(isA<TurboJpegException>()));
    });

    test('rejects truncated data', () {
      final jpeg = tj.encode(_ramp(37, 23), 37, 23);
      expect(
        () => tj.decodeToYuv420(Uint8List.sublistView(jpeg, 0, 200)),
        throwsA(isA<TurboJpegException>()),
      );
    });
  });

  group('TurboJpeg.compressFromYuv420Planes', () {
    test('encodes planes of any size, and they decode back', () {
      for (final (w, h) in _sizes) {
        final what = '$w×$h';
        final src = _i420(_ramp(w, h), w, h);
        final jpeg = tj.compressFromYuv420Planes(
          src.y,
          src.u,
          src.v,
          w,
          h,
          quality: 100,
          flags: flags,
        );
        final header = tj.getHeader(jpeg);
        expect(
          (header.width, header.height, header.subsampling),
          (w, h, Subsampling.y420),
          reason: what,
        );
        final back = tj.decodeToYuv420(jpeg, flags: flags);
        _expectNear(back.y, src.y, 2, '$what Y');
        _expectNear(back.u, src.u, 2, '$what U');
        _expectNear(back.v, src.v, 2, '$what V');
      }
    });

    test('re-encodes what decodeToYuv420 returns, from any subsampling', () {
      const w = 37, h = 23;
      for (final ss in Subsampling.values) {
        final jpeg = tj.encode(_ramp(w, h), w, h, subsampling: ss);
        final p = tj.decodeToYuv420(jpeg);
        final again = tj.compressFromYuv420Planes(p.y, p.u, p.v, w, h);
        final header = tj.getHeader(again);
        expect(
          (header.width, header.height, header.subsampling),
          (w, h, Subsampling.y420),
          reason: ss.name,
        );
      }
    });
  });

  group('TurboJpeg.compressFromYuv420PlanesPtr', () {
    test('reads the planes and nothing around them', () {
      // What lies next to a plane in memory (row padding, whatever follows
      // the last row) is not the caller's to give and must not reach the
      // JPEG. The result is the same as from the tightly packed lists.
      for (final (w, h) in _sizes) {
        final cw = (w + 1) ~/ 2, ch = (h + 1) ~/ 2;
        final src = _i420(_ramp(w, h), w, h);
        final want = tj.compressFromYuv420Planes(src.y, src.u, src.v, w, h);

        for (final pad in [0, 5]) {
          for (final surround in [0x00, 0xFF]) {
            final y = _nativePlane(src.y, w, h, w + pad, surround);
            final u = _nativePlane(src.u, cw, ch, cw + pad, surround);
            final v = _nativePlane(src.v, cw, ch, cw + pad, surround);
            try {
              expect(
                tj.compressFromYuv420PlanesPtr(
                  y,
                  w + pad,
                  u,
                  cw + pad,
                  v,
                  cw + pad,
                  w,
                  h,
                ),
                want,
                reason: '$w×$h, stride +$pad, surrounded by $surround',
              );
              if (pad == 0) {
                expect(
                  tj.compressFromYuv420PlanesPtr(y, 0, u, 0, v, 0, w, h),
                  want,
                  reason: '$w×$h, stride 0, surrounded by $surround',
                );
              }
            } finally {
              malloc
                ..free(y)
                ..free(u)
                ..free(v);
            }
          }
        }
      }
    });
  });
}

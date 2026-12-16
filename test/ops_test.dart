import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:imagekit_ffi/src/ops/ops.dart';
import 'package:test/test.dart';

import 'support/output_fill.dart';
import 'support/reference_transform.dart';

/// The native pixel operations against the plain Dart loop they replaced.
/// `tool/ops_harness` checks the C code more widely (every pixel size and
/// row stride, under sanitizers); here the point is that what Dart calls
/// gives the reference result, bindings included.
void main() {
  Uint8List noise(int length, [int seed = 7]) {
    final random = Random(seed);
    return Uint8List.fromList(
      List.generate(length, (_) => random.nextInt(256)),
    );
  }

  group('transformRgba equals the reference loop', () {
    const sizes = [(1, 1), (1, 7), (7, 1), (3, 5), (64, 48), (257, 131)];
    for (final (w, h) in sizes) {
      final rgba = noise(w * h * 4, w * 1000 + h);
      for (final op in TransformOp.values) {
        test('${w}x$h ${op.name}', () {
          final before = Uint8List.fromList(rgba);
          for (final options in [XformOptions.none, XformOptions.gray]) {
            final want = referenceTransformRgba(
              rgba,
              w,
              h,
              op: op,
              options: options,
            );
            final (zeros, ones) = underBothFills(
              () => transformRgba(rgba, w, h, op: op, options: options),
            );
            expect((zeros.width, zeros.height), (want.width, want.height));
            expect(zeros.pixels, want.pixels);
            expect(ones.pixels, want.pixels);
          }
          expect(rgba, before, reason: 'the input must not be modified');
        });
      }
    }

    test('crop, alone and before each transform', () {
      const w = 64, h = 48;
      final rgba = noise(w * h * 4);
      const rects = [
        (0, 0, w, h),
        (0, 0, 1, 1),
        (w - 1, h - 1, 1, 1),
        (5, 3, 16, 10),
        (0, 7, w, 9),
        (11, 0, 13, h),
      ];
      for (final (x, y, cw, ch) in rects) {
        for (final op in TransformOp.values) {
          for (final gray in [0, XformOptions.gray]) {
            final options = XformOptions.crop | gray;
            final want = referenceTransformRgba(
              rgba,
              w,
              h,
              op: op,
              options: options,
              cropX: x,
              cropY: y,
              cropW: cw,
              cropH: ch,
            );
            final (zeros, ones) = underBothFills(
              () => transformRgba(
                rgba,
                w,
                h,
                op: op,
                options: options,
                cropX: x,
                cropY: y,
                cropW: cw,
                cropH: ch,
              ),
            );
            final reason = '${op.name} of $cw×$ch at ($x,$y), gray=$gray';
            expect(
              (zeros.width, zeros.height),
              (want.width, want.height),
              reason: reason,
            );
            expect(zeros.pixels, want.pixels, reason: reason);
            expect(ones.pixels, want.pixels, reason: reason);
          }
        }
      }
    });

    test('a view that does not start on a 4-byte boundary', () {
      const w = 9, h = 5;
      final backing = noise(w * h * 4 + 3);
      final view = Uint8List.sublistView(backing, 3);
      for (final op in TransformOp.values) {
        expect(
          transformRgba(view, w, h, op: op).pixels,
          referenceTransformRgba(view, w, h, op: op).pixels,
          reason: op.name,
        );
      }
    });

    test('bytes after the image are ignored', () {
      const w = 6, h = 4;
      final rgba = noise(w * h * 4 + 100);
      final got = transformRgba(rgba, w, h, op: TransformOp.rot90);
      expect(got.pixels, hasLength(w * h * 4));
      expect(
        got.pixels,
        referenceTransformRgba(rgba, w, h, op: TransformOp.rot90).pixels,
      );
    });

    test('rejects bad arguments', () {
      final rgba = Uint8List(4 * 4 * 4);
      expect(() => transformRgba(rgba, 4, 5), throwsArgumentError);
      expect(() => transformRgba(rgba, 0, 4), throwsArgumentError);
      expect(() => transformRgba(rgba, 4, -1), throwsArgumentError);
      expect(() => transformRgba(rgba, 1 << 20, 1 << 20), throwsArgumentError);
      for (final (x, y, cw, ch) in [
        (-1, 0, 2, 2),
        (0, -1, 2, 2),
        (3, 0, 2, 2),
        (0, 3, 2, 2),
        (0, 0, 5, 1),
      ]) {
        expect(
          () => transformRgba(
            rgba,
            4,
            4,
            options: XformOptions.crop,
            cropX: x,
            cropY: y,
            cropW: cw,
            cropH: ch,
          ),
          throwsArgumentError,
          reason: '$cw×$ch at ($x,$y)',
        );
      }
    });
  });

  // One call per binding with arguments that are all different, so that two
  // swapped parameters cannot give the right answer by accident.
  group('bindings', () {
    late Arena arena;
    setUp(() => arena = Arena());
    tearDown(() => arena.releaseAll());

    Pointer<Uint8> native(List<int> bytes) {
      final p = arena<Uint8>(bytes.length);
      p.asTypedList(bytes.length).setAll(0, bytes);
      return p;
    }

    test('version', () {
      final out = arena<Uint8>(64);
      expect(opsVersionStr(out, 64), opsOk);
      expect(out.cast<Utf8>().toDartString(), contains('stb_image_resize2'));
    });

    test('transform: 3 bytes per pixel, both strides padded', () {
      const w = 5, h = 3, bpp = 3, srcStride = 17, dstStride = 11;
      final src = noise(srcStride * h);
      final dst = arena<Uint8>(dstStride * w);
      expect(
        opsTransform(
          native(src),
          w,
          h,
          srcStride,
          bpp,
          TransformOp.rot90.value,
          dst,
          dstStride,
        ),
        opsOk,
      );
      final out = dst.asTypedList(dstStride * w);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          // rot90: (x, y) lands at (h - 1 - y, x) in an h-wide image.
          final from = y * srcStride + x * bpp;
          final to = x * dstStride + (h - 1 - y) * bpp;
          expect(
            out.sublist(to, to + bpp),
            src.sublist(from, from + bpp),
            reason: '($x,$y)',
          );
        }
      }
    });

    test('transform in place: 1 byte per pixel', () {
      const w = 4, h = 3, stride = 6;
      final src = noise(stride * h);
      final px = native(src);
      expect(
        opsTransformInPlace(px, w, h, stride, 1, TransformOp.rot180.value),
        opsOk,
      );
      final out = px.asTypedList(stride * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          expect(
            out[(h - 1 - y) * stride + (w - 1 - x)],
            src[y * stride + x],
            reason: '($x,$y)',
          );
        }
        expect(
          out.sublist(y * stride + w, (y + 1) * stride),
          src.sublist(y * stride + w, (y + 1) * stride),
          reason: 'row padding',
        );
      }
      expect(
        opsTransformInPlace(px, w, h, stride, 1, TransformOp.rot90.value),
        opsBadArguments,
      );
    });

    test('crop', () {
      const w = 7, h = 6, bpp = 4, x = 2, y = 1, cw = 3, ch = 4;
      final src = noise(w * h * bpp);
      final dst = arena<Uint8>(cw * ch * bpp);
      expect(opsCrop(native(src), w, h, 0, bpp, x, y, cw, ch, dst, 0), opsOk);
      final out = dst.asTypedList(cw * ch * bpp);
      for (var r = 0; r < ch; r++) {
        final from = ((y + r) * w + x) * bpp;
        expect(
          out.sublist(r * cw * bpp, (r + 1) * cw * bpp),
          src.sublist(from, from + cw * bpp),
        );
      }
      expect(
        opsCrop(native(src), w, h, 0, bpp, x, y, w, ch, dst, 0),
        opsBadArguments,
      );
    });

    test('convert: channel order, gray and flattening', () {
      // red at half alpha, then opaque blue
      final src = native([255, 0, 0, 128, 0, 0, 255, 255]);
      final bgra = arena<Uint8>(8);
      expect(
        opsConvert(
          src,
          2,
          1,
          0,
          PixelFormat.rgba.value,
          bgra,
          0,
          PixelFormat.bgra.value,
          0,
          0,
        ),
        opsOk,
      );
      expect(bgra.asTypedList(8), [0, 0, 255, 128, 255, 0, 0, 255]);

      final gray = arena<Uint8>(2);
      expect(
        opsConvert(
          src,
          2,
          1,
          0,
          PixelFormat.rgba.value,
          gray,
          0,
          PixelFormat.gray.value,
          0,
          0,
        ),
        opsOk,
      );
      expect(gray.asTypedList(2), [77, 29]); // BT.601, alpha dropped

      // Over a 0x102030 background: red at 128/255 gives 136, 16, 24.
      final rgb = arena<Uint8>(6);
      expect(
        opsConvert(
          src,
          2,
          1,
          0,
          PixelFormat.rgba.value,
          rgb,
          0,
          PixelFormat.rgb.value,
          0x102030,
          convertFlatten,
        ),
        opsOk,
      );
      expect(rgb.asTypedList(6), [136, 16, 24, 0, 0, 255]);
    });

    test('desaturate keeps the format and the alpha', () {
      final px = native([255, 0, 0, 128, 10, 200, 30, 7]);
      expect(opsDesaturate(px, 2, 1, 0, PixelFormat.rgba.value), opsOk);
      final y = (77 * 10 + 150 * 200 + 29 * 30 + 128) >> 8;
      expect(px.asTypedList(8), [77, 77, 77, 128, y, y, y, 7]);
    });

    test('is opaque', () {
      final px = native([1, 2, 3, 255, 4, 5, 6, 255]);
      expect(opsIsOpaque(px, 2, 1, 0, PixelFormat.rgba.value), 1);
      px[7] = 254;
      expect(opsIsOpaque(px, 2, 1, 0, PixelFormat.rgba.value), 0);
      // The same bytes read as ARGB have their alpha first.
      expect(opsIsOpaque(px, 2, 1, 0, PixelFormat.argb.value), 0);
      expect(opsIsOpaque(px, 2, 1, 0, PixelFormat.rgbx.value), 1);
    });

    test('resize: source and destination are not swapped', () {
      // 4x2 gray, left half black and right half white, into 2x1.
      final src = native([0, 0, 255, 255, 0, 0, 255, 255]);
      final dst = arena<Uint8>(2);
      expect(
        opsResize(src, 4, 2, 0, dst, 2, 1, 0, PixelFormat.gray.value, 2, 0),
        opsOk,
      );
      expect(dst.asTypedList(2), [0, 255]);
      expect(
        opsResize(src, 4, 2, 0, dst, 2, 1, 0, PixelFormat.cmyk.value, 2, 0),
        opsBadArguments,
      );
      expect(
        opsResize(src, 4, 2, 0, dst, 2, 1, 0, PixelFormat.gray.value, 99, 0),
        opsBadArguments,
      );
    });
  });
}

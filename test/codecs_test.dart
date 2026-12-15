import 'dart:ffi' as ffi;
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

Uint8List _gradientRgba(int w, int h) {
  final px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      px[i] = (x * 255 ~/ (w - 1));
      px[i + 1] = (y * 255 ~/ (h - 1));
      px[i + 2] = 128;
      px[i + 3] = 255;
    }
  }
  return px;
}

void main() {
  const w = 37, h = 23; // odd sizes on purpose
  final rgba = _gradientRgba(w, h);

  final codecs = <String, ImageCodec>{
    'jpeg': TurboJpeg(),
    'png': PngKit(),
    'webp': WebpKit(),
  };

  for (final MapEntry(key: name, value: codec) in codecs.entries) {
    group(name, () {
      test('reports a version', () {
        expect(codec.versionString(), isNotEmpty);
      });

      test('encode → header → decode round-trip', () {
        final encoded = codec.encode(
          rgba,
          w,
          h,
          subsampling: Subsampling.y420,
          quality: 90,
        );
        expect(encoded, isNotEmpty);

        final header = codec.getHeader(encoded);
        expect(header.width, w);
        expect(header.height, h);

        final decoded = codec.decode(encoded, pixelFormat: PixelFormat.rgba);
        expect(decoded.length, w * h * 4);
      });

      test('defaults are RGBA on both decode and encode', () {
        // Through the shared interface, decode → encode must round-trip
        // without naming a pixel format.
        final decoded = codec.decode(codec.encode(rgba, w, h));
        expect(decoded.length, w * h * 4);
        expect(codec.getHeader(codec.encode(decoded, w, h)).width, w);
      });
    });
  }

  test('jpeg: getHeader reports every subsampling, and each decodes', () {
    // 4:4:1 included: TurboJPEG has reported it since 3.0.
    final tj = TurboJpeg();
    for (final ss in Subsampling.values) {
      final jpeg = tj.encode(rgba, w, h, subsampling: ss);
      expect(tj.getHeader(jpeg).subsampling, ss);
      expect(tj.decode(jpeg).length, w * h * 4, reason: ss.name);
    }
  });

  test('jpeg → YUV420 planes → jpeg', () {
    final tj = TurboJpeg();
    final jpeg = tj.encode(rgba, w, h, subsampling: Subsampling.y420);
    final planes = tj.decodeToYuv420(jpeg);
    final (ySize, uSize, vSize) = tj.yuv420PlaneSizes(w, h);
    expect(planes.y.length, ySize);
    expect(planes.u.length, uSize);
    expect(planes.v.length, vSize);
    final again = tj.compressFromYuv420Planes(
      planes.y,
      planes.u,
      planes.v,
      w,
      h,
    );
    expect(tj.getHeader(again).width, w);
  });

  test('outputs owned by finalizers survive many calls', () {
    // Decode/encode outputs are native buffers freed on GC. Churn enough of
    // them that collections happen mid-loop, and keep using older results.
    final png = PngKit();
    final kept = <Uint8List>[];
    for (var i = 0; i < 300; i++) {
      final encoded = png.encode(rgba, w, h, compressionLevel: 1);
      final decoded = png.decode(encoded);
      if (i % 50 == 0) kept.add(decoded);
    }
    for (final d in kept) {
      expect(d, rgba);
    }
  });

  group('png options', () {
    final png = PngKit();

    test('every level and filter mask stays lossless', () {
      for (final level in [0, 1, 6, 9]) {
        for (final filters in [
          PngFilters.none,
          PngFilters.sub,
          PngFilters.paeth,
          PngFilters.adaptive,
        ]) {
          final encoded = png.encode(
            rgba,
            w,
            h,
            compressionLevel: level,
            filters: filters,
          );
          expect(png.decode(encoded), rgba, reason: 'L$level f$filters');
        }
      }
    });

    test('rejects out-of-range options', () {
      expect(
        () => png.encode(rgba, w, h, compressionLevel: 10),
        throwsRangeError,
      );
      expect(() => png.encode(rgba, w, h, filters: 0), throwsArgumentError);
      expect(() => png.encode(rgba, w, h, filters: 0x1F), throwsArgumentError);
    });
  });

  test('png round-trip is lossless', () {
    final png = PngKit();
    final decoded = png.decode(
      png.encode(rgba, w, h),
      pixelFormat: PixelFormat.rgba,
    );
    expect(decoded, rgba);
  });

  test('webp s444 (lossless path) encodes', () {
    final webp = WebpKit();
    final encoded = webp.encode(
      rgba,
      w,
      h,
      subsampling: Subsampling.s444,
      quality: 100,
    );
    expect(webp.getHeader(encoded).width, w);
    // Must be bit-exact, alpha and RGB under transparent pixels included.
    expect(webp.decode(encoded), rgba);
  });

  test('webp s444 is exact at any quality', () {
    // Noise, and 64 pixels or more on a side: below that libwebp skips the
    // near-lossless pass that a quality under 100 used to switch on.
    const n = 256;
    final random = Random(7);
    final noise = Uint8List.fromList(
      List.generate(n * n * 4, (_) => random.nextInt(256)),
    );
    final webp = WebpKit();
    for (final quality in [0, 50, 90, 100]) {
      final encoded = webp.encode(
        noise,
        n,
        n,
        subsampling: Subsampling.s444,
        quality: quality,
      );
      expect(webp.decode(encoded), noise, reason: 'quality $quality');
    }
    // Default quality.
    expect(
      webp.decode(webp.encode(noise, n, n, subsampling: Subsampling.s444)),
      noise,
    );
  });

  group('TurboJpeg.compressFromYuv420PlanesPtr', () {
    final tj = TurboJpeg();
    const cw = (w + 1) ~/ 2, ch = (h + 1) ~/ 2;

    late ffi.Pointer<ffi.Uint8> y, u, v;
    setUp(() {
      y = calloc<ffi.Uint8>(w * h);
      u = calloc<ffi.Uint8>(cw * ch);
      v = calloc<ffi.Uint8>(cw * ch);
    });
    tearDown(() {
      calloc
        ..free(y)
        ..free(u)
        ..free(v);
    });

    test('encodes tightly packed planes', () {
      final jpeg = tj.compressFromYuv420PlanesPtr(y, w, u, cw, v, cw, w, h);
      expect(tj.getHeader(jpeg).width, w);
    });

    test('accepts stride 0 (tight)', () {
      final jpeg = tj.compressFromYuv420PlanesPtr(y, 0, u, 0, v, 0, w, h);
      expect(tj.getHeader(jpeg).height, h);
    });

    test('rejects strides smaller than the plane width', () {
      expect(
        () => tj.compressFromYuv420PlanesPtr(y, w - 1, u, cw, v, cw, w, h),
        throwsArgumentError,
      );
      expect(
        () => tj.compressFromYuv420PlanesPtr(y, w, u, cw - 1, v, cw, w, h),
        throwsArgumentError,
      );
    });

    test('rejects negative strides and bad dimensions', () {
      expect(
        () => tj.compressFromYuv420PlanesPtr(y, -w, u, cw, v, cw, w, h),
        throwsArgumentError,
      );
      expect(
        () => tj.compressFromYuv420PlanesPtr(y, w, u, cw, v, cw, 0, h),
        throwsArgumentError,
      );
    });

    test('rejects null pointers', () {
      expect(
        () =>
            tj.compressFromYuv420PlanesPtr(ffi.nullptr, w, u, cw, v, cw, w, h),
        throwsArgumentError,
      );
    });
  });
}

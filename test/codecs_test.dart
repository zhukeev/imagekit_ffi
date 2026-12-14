import 'dart:ffi' as ffi;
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
    });
  }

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

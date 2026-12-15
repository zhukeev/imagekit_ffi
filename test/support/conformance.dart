import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'output_fill.dart';

/// Checks shared by every codec.
///
/// [fixtures] maps a file under `test/fixtures/` to its reference RGBA
/// (decoded by an independent implementation, usually Pillow). [lossless]
/// codecs must reproduce pixels exactly; lossy ones within [tolerance] on
/// average per channel.
void codecConformance(
  String name,
  ImageCodec Function() create, {
  Map<String, String> fixtures = const {},
  bool lossless = true,
  double tolerance = 0,
  Set<PixelFormat> skipFormats = const {PixelFormat.cmyk},
}) {
  group('$name conformance', () {
    final codec = create();
    final rgba = File('test/fixtures/bmp/rgba32.rgba').readAsBytesSync();
    const w = 37, h = 23;

    test('reports a version', () => expect(codec.versionString(), isNotEmpty));

    for (final MapEntry(key: file, value: ref) in fixtures.entries) {
      test('matches reference decoder on $file', () {
        final bytes = File('test/fixtures/$file').readAsBytesSync();
        final expected = File('test/fixtures/$ref').readAsBytesSync();
        final header = codec.getHeader(bytes);
        final got = codec.decode(bytes);
        expect(got.length, header.width * header.height * 4);
        _expectClose(got, expected, tolerance);
      });
    }

    test('RGBA round-trip', () {
      final out = codec.decode(codec.encode(rgba, w, h));
      _expectClose(out, rgba, tolerance);
    });

    test('every pixel format round-trips', () {
      for (final pf in PixelFormat.values.where(
        (f) => !skipFormats.contains(f),
      )) {
        final px = codec.decode(codec.encode(rgba, w, h), pixelFormat: pf);
        expect(px.length, w * h * pf.bytesPerPixel, reason: '$pf');
        final again = codec.decode(
          codec.encode(px, w, h, pixelFormat: pf),
          pixelFormat: pf,
        );
        _expectClose(again, px, tolerance, reason: '$pf');
      }
    });

    test('every pixel format means the same colours', () {
      final ref = codec.decode(codec.encode(rgba, w, h));
      for (final pf in PixelFormat.values.where(
        (f) => !skipFormats.contains(f) && f != PixelFormat.gray,
      )) {
        final out = codec.decode(
          codec.encode(_toFormat(ref, pf), w, h, pixelFormat: pf),
        );
        final alpha = _hasAlpha(pf);
        final got = Uint8List(w * h * 4), want = Uint8List(w * h * 4);
        for (var i = 0; i < w * h * 4; i += 4) {
          for (var c = 0; c < 3; c++) {
            got[i + c] = out[i + c];
            want[i + c] = ref[i + c];
          }
          got[i + 3] = out[i + 3];
          want[i + 3] = alpha ? ref[i + 3] : 255;
        }
        _expectClose(got, want, tolerance, reason: '$pf');
      }
    });

    test('decode writes every output byte, and only those', () {
      // The output buffer starts uninitialised, so whatever a decoder skips
      // reaches the caller as stale memory. Transparency is where that
      // happens: a pixel that is "not drawn" must still get a value.
      final inputs = {
        'translucent image': codec.encode(_translucentRgba(w, h), w, h),
        for (final file in fixtures.keys)
          file: File('test/fixtures/$file').readAsBytesSync(),
      };
      for (final MapEntry(key: input, value: bytes) in inputs.entries) {
        for (final pf in PixelFormat.values.where(
          (f) => !skipFormats.contains(f),
        )) {
          final (a, b) = underBothFills(
            () => codec.decode(bytes, pixelFormat: pf),
          );
          expect(a, b, reason: '$input as $pf');
        }
      }
    });

    test('honours a row pitch', () {
      const pitch = w * 4 + 12;
      final padded = Uint8List(pitch * h);
      for (var y = 0; y < h; y++) {
        padded.setRange(y * pitch, y * pitch + w * 4, rgba, y * w * 4);
      }
      final out = codec.decode(codec.encode(padded, w, h, pitchBytes: pitch));
      _expectClose(out, rgba, tolerance);
    });

    // An encoder reads `height` rows of `width * bpp` bytes, one pitch
    // apart. Numbers that do not fit the buffer must stop in Dart: the
    // native side would read past the end of its copy.
    test('encode rejects a pitch shorter than a row', () {
      for (final pitch in [w * 4 - 1, 1, 0, -w * 4]) {
        expect(
          () => codec.encode(rgba, w, h, pitchBytes: pitch),
          throwsArgumentError,
          reason: 'pitch $pitch',
        );
      }
    });

    test('encode rejects a size that is not positive', () {
      for (final (bw, bh) in [(0, h), (w, 0), (-w, h), (w, -h), (-w, -h)]) {
        expect(
          () => codec.encode(rgba, bw, bh),
          throwsArgumentError,
          reason: '$bw×$bh',
        );
      }
    });

    test('encode rejects a buffer shorter than the image', () {
      final short = Uint8List.sublistView(rgba, 0, w * h * 4 - 1);
      expect(() => codec.encode(short, w, h), throwsArgumentError);
      // One row fewer than a padded pitch needs.
      expect(
        () => codec.encode(rgba, w, h, pitchBytes: w * 4 + 4),
        throwsArgumentError,
      );
    });

    test('encode rejects more than 2^28 pixels', () {
      expect(
        () => codec.encode(rgba, 16385, 16384),
        throwsA(
          isA<ArgumentError>().having(
            (e) => '${e.message}',
            'message',
            contains('too large'),
          ),
        ),
      );
    });

    test('transform rot90 swaps dimensions', () {
      final rotated = codec.transform(
        codec.encode(rgba, w, h),
        op: TransformOp.rot90,
      );
      final hd = codec.getHeader(rotated);
      expect((hd.width, hd.height), (h, w));
    });

    test('rejects garbage', () {
      expect(
        () => codec.getHeader(Uint8List.fromList(List.filled(64, 7))),
        throwsA(isA<ImageKitException>()),
      );
    });

    test('rejects truncated data without crashing', () {
      final enc = codec.encode(rgba, w, h);
      for (final cut in [0, 8, enc.length ~/ 2]) {
        final part = Uint8List.sublistView(enc, 0, cut);
        try {
          codec.decode(part);
        } on ImageKitException {
          // expected
        }
      }
    });

    if (lossless) {
      test('lossless', () {
        expect(codec.decode(codec.encode(rgba, w, h)), rgba);
      });
    }
  });
}

void _expectClose(
  Uint8List got,
  Uint8List want,
  double tolerance, {
  String? reason,
}) {
  expect(got.length, want.length, reason: reason);
  if (tolerance == 0) {
    expect(got, want, reason: reason);
    return;
  }
  var sum = 0;
  for (var i = 0; i < got.length; i++) {
    sum += (got[i] - want[i]).abs();
  }
  expect(sum / got.length, lessThanOrEqualTo(tolerance), reason: reason);
}

/// Opaque, fully transparent (with colour underneath) and partly transparent
/// pixels, side by side.
Uint8List _translucentRgba(int w, int h) {
  final px = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      px[i] = x * 255 ~/ (w - 1);
      px[i + 1] = y * 255 ~/ (h - 1);
      px[i + 2] = 255 - px[i];
      px[i + 3] = switch (x * 3 ~/ w) {
        0 => 255,
        1 => 0,
        _ => 16 + y * 224 ~/ (h - 1),
      };
    }
  }
  return px;
}

bool _hasAlpha(PixelFormat pf) => const {
  PixelFormat.rgba,
  PixelFormat.bgra,
  PixelFormat.abgr,
  PixelFormat.argb,
}.contains(pf);

/// Independent RGBA → [pf] conversion (X bytes are 255).
Uint8List _toFormat(Uint8List rgba, PixelFormat pf) {
  final n = rgba.length ~/ 4, bpp = pf.bytesPerPixel;
  final out = Uint8List(n * bpp);
  for (var i = 0; i < n; i++) {
    final r = rgba[i * 4], g = rgba[i * 4 + 1], b = rgba[i * 4 + 2];
    final a = rgba[i * 4 + 3];
    final px = switch (pf) {
      PixelFormat.rgb => [r, g, b],
      PixelFormat.bgr => [b, g, r],
      PixelFormat.rgbx => [r, g, b, 255],
      PixelFormat.bgrx => [b, g, r, 255],
      PixelFormat.xbgr => [255, b, g, r],
      PixelFormat.xrgb => [255, r, g, b],
      PixelFormat.rgba => [r, g, b, a],
      PixelFormat.bgra => [b, g, r, a],
      PixelFormat.abgr => [a, b, g, r],
      PixelFormat.argb => [a, r, g, b],
      _ => throw UnsupportedError('$pf'),
    };
    out.setRange(i * bpp, i * bpp + bpp, px);
  }
  return out;
}

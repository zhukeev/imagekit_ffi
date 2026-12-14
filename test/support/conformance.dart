import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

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

    test('honours a row pitch', () {
      const pitch = w * 4 + 12;
      final padded = Uint8List(pitch * h);
      for (var y = 0; y < h; y++) {
        padded.setRange(y * pitch, y * pitch + w * 4, rgba, y * w * 4);
      }
      final out = codec.decode(codec.encode(padded, w, h, pitchBytes: pitch));
      _expectClose(out, rgba, tolerance);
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

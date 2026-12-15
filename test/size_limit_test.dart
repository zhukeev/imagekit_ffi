import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/png_file.dart';

/// The limit is 2^28 pixels: 16384 × 16384 is the last size inside it.
const _allowed = (16384, 16384);
const _justOver = [(16385, 16384), (16384, 16385)];

/// A one-pixel PNG whose header declares [w] × [h].
Uint8List _png(int w, int h) => pngFile(
  1,
  1,
  0,
  const [
    [128],
  ],
  declaredWidth: w,
  declaredHeight: h,
);

/// A small JPEG whose frame header is patched to declare [w] × [h].
Uint8List _jpeg(int w, int h) {
  final jpeg = Uint8List.fromList(
    TurboJpeg().encode(Uint8List(16 * 16 * 4), 16, 16),
  );
  // Walk the segments from SOI to the frame header (SOF0..SOF2).
  var i = 2;
  while (i + 9 < jpeg.length) {
    expect(jpeg[i], 0xFF, reason: 'marker expected at $i');
    final marker = jpeg[i + 1];
    if (marker >= 0xC0 && marker <= 0xC2) {
      // length(2) precision(1) height(2) width(2)
      jpeg[i + 5] = h >> 8;
      jpeg[i + 6] = h & 0xFF;
      jpeg[i + 7] = w >> 8;
      jpeg[i + 8] = w & 0xFF;
      return jpeg;
    }
    i += 2 + (jpeg[i + 2] << 8 | jpeg[i + 3]);
  }
  fail('no frame header in the JPEG');
}

Matcher _throwsTooLarge<T extends ImageKitException>() => throwsA(
  isA<T>().having((e) => e.message, 'message', contains('too large')),
);

void main() {
  // Nothing here may allocate for the declared size: 65535 × 65535 would be
  // 16 GiB of RGBA.
  group('PNG', () {
    final png = PngKit();
    final tooLarge = _throwsTooLarge<PngException>();

    test('getHeader accepts 2^28 pixels', () {
      final header = png.getHeader(_png(_allowed.$1, _allowed.$2));
      expect((header.width, header.height), _allowed);
    });

    for (final (w, h) in [..._justOver, (65535, 65535)]) {
      test('getHeader rejects $w×$h', () {
        expect(() => png.getHeader(_png(w, h)), tooLarge);
      });
      test('decode rejects $w×$h', () {
        expect(() => png.decode(_png(w, h)), tooLarge);
      });
      test('transform rejects $w×$h', () {
        expect(
          () => png.transform(_png(w, h), op: TransformOp.rot90),
          tooLarge,
        );
      });
    }
  });

  group('JPEG', () {
    final jpeg = TurboJpeg();
    final tooLarge = _throwsTooLarge<TurboJpegException>();

    test('getHeader accepts 2^28 pixels', () {
      final header = jpeg.getHeader(_jpeg(_allowed.$1, _allowed.$2));
      expect((header.width, header.height), _allowed);
    });

    // libjpeg itself refuses more than 65500 pixels a side.
    for (final (w, h) in [..._justOver, (65500, 65500)]) {
      test('getHeader rejects $w×$h', () {
        expect(() => jpeg.getHeader(_jpeg(w, h)), tooLarge);
      });
      test('decode rejects $w×$h', () {
        expect(() => jpeg.decode(_jpeg(w, h)), tooLarge);
      });
      test('decodeToYuv420 rejects $w×$h', () {
        expect(() => jpeg.decodeToYuv420(_jpeg(w, h)), tooLarge);
      });
      test('transform rejects $w×$h', () {
        expect(
          () => jpeg.transform(_jpeg(w, h), op: TransformOp.rot90),
          tooLarge,
        );
      });
    }
  });
}

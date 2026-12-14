import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/conformance.dart';

void main() {
  codecConformance(
    'tiff',
    TiffCodec.new,
    fixtures: {
      for (final name in [
        'rgb_none',
        'rgb_lzw',
        'rgba_deflate',
        'gray_packbits',
        'pal4',
        'mono1',
      ])
        'tiff/$name.tif': 'tiff/$name.rgba',
    },
  );

  group('tiff', () {
    final tiff = TiffCodec();
    final rgba = File('test/fixtures/bmp/rgba32.rgba').readAsBytesSync();
    const w = 37, h = 23;

    test('every compression round-trips losslessly', () {
      for (final c in TiffCompression.values) {
        final enc = tiff.encode(rgba, w, h, compression: c);
        expect(tiff.decode(enc), rgba, reason: c.name);
      }
    });

    test('deflate level trades size for speed', () {
      final fast = tiff.encode(rgba, w, h, deflateLevel: 1);
      final best = tiff.encode(rgba, w, h, deflateLevel: 9);
      expect(best.length, lessThanOrEqualTo(fast.length));
    });

    test('gray input writes a 1-sample image', () {
      final gray = tiff.decode(
        tiff.encode(rgba, w, h),
        pixelFormat: PixelFormat.gray,
      );
      final enc = tiff.encode(gray, w, h, pixelFormat: PixelFormat.gray);
      expect(tiff.decode(enc, pixelFormat: PixelFormat.gray), gray);
      expect(
        enc.length,
        lessThan(
          tiff.encode(rgba, w, h, compression: TiffCompression.none).length,
        ),
      );
    });

    test('counts pages and decodes the first', () {
      final bytes = File('test/fixtures/tiff/pages.tif').readAsBytesSync();
      expect(tiff.pageCount(bytes), 2);
      final rgb = File('test/fixtures/tiff/rgb_none.rgba').readAsBytesSync();
      expect(tiff.decode(bytes), rgb);
    });

    test('rejects garbage and truncated input', () {
      expect(
        () => tiff.decode(Uint8List.fromList(List.filled(64, 7))),
        throwsA(isA<TiffException>()),
      );
      final good = tiff.encode(rgba, w, h);
      expect(
        () => tiff.decode(Uint8List.sublistView(good, 0, good.length ~/ 3)),
        throwsA(isA<TiffException>()),
      );
    });
  });
}

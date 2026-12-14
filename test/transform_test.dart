import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

/// Every codec's transform must agree with [transformRgba] (the reference),
/// whether it runs natively (PNG, WebP) or in Dart (BMP, QOI). Only lossless
/// codecs/settings are compared, so pixels must match exactly.
void main() {
  final rgba = File('test/fixtures/bmp/rgba32.rgba').readAsBytesSync();
  const w = 37, h = 23;

  final codecs = <String, (ImageCodec, List<int> Function(ImageCodec))>{
    'png': (PngKit(), (c) => c.encode(rgba, w, h)),
    'webp lossless': (
      WebpKit(),
      (c) => c.encode(rgba, w, h, subsampling: Subsampling.s444, quality: 100),
    ),
    'bmp': (BmpCodec(), (c) => c.encode(rgba, w, h)),
    'qoi': (QoiCodec(), (c) => c.encode(rgba, w, h)),
  };

  for (final MapEntry(key: name, value: (codec, encode)) in codecs.entries) {
    group(name, () {
      final source = encode(codec);
      for (final op in TransformOp.values) {
        test('$op', () {
          final want = transformRgba(rgba, w, h, op: op);
          final out = codec.transform(source.toList().toBytes(), op: op);
          final hd = codec.getHeader(out);
          expect((hd.width, hd.height), (want.width, want.height));
          expect(codec.decode(out), want.pixels);
        });
      }

      test('crop', () {
        final want = transformRgba(
          rgba,
          w,
          h,
          options: XformOptions.crop,
          cropX: 5,
          cropY: 3,
          cropW: 16,
          cropH: 10,
        );
        final out = codec.transform(
          source.toList().toBytes(),
          options: XformOptions.crop,
          cropX: 5,
          cropY: 3,
          cropW: 16,
          cropH: 10,
        );
        expect(codec.decode(out), want.pixels);
      });
    });
  }
}

extension on List<int> {
  Uint8List toBytes() => Uint8List.fromList(this);
}

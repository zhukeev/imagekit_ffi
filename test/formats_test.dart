import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

void main() {
  final fixtures = {
    'jxl/photo.jpg': ImageFormat.jpeg,
    'bmp/rgb24.bmp': ImageFormat.bmp,
    'qoi/rgba.qoi': ImageFormat.qoi,
    'gif/anim.gif': ImageFormat.gif,
    'webp/anim.webp': ImageFormat.webp,
    'tiff/rgb_lzw.tif': ImageFormat.tiff,
    'avif/rgb420.avif': ImageFormat.avif,
    'avif/anim.avif': ImageFormat.avif,
    'jxl/rgb_d1.jxl': ImageFormat.jxl,
    'jxl/from_jpeg.jxl': ImageFormat.jxl,
  };

  for (final MapEntry(key: file, value: format) in fixtures.entries) {
    test('detects $file and decodes it with the matching codec', () {
      final bytes = File('test/fixtures/$file').readAsBytesSync();
      expect(ImageFormat.detect(bytes), format);
      final codec = ImageFormat.detect(bytes)!.codec();
      final header = codec.getHeader(bytes);
      expect(codec.decode(bytes).length, header.width * header.height * 4);
    });
  }

  test('every codec output is detected as its own format', () {
    final rgba = File('test/fixtures/bmp/rgba32.rgba').readAsBytesSync();
    for (final format in ImageFormat.values) {
      final enc = format.codec().encode(rgba, 37, 23);
      expect(ImageFormat.detect(enc), format, reason: format.name);
    }
  });

  test('returns null for unknown or short input', () {
    expect(ImageFormat.detect(Uint8List(0)), isNull);
    expect(ImageFormat.detect(Uint8List.fromList('BM'.codeUnits)), isNull);
    expect(ImageFormat.detect(Uint8List.fromList(List.filled(32, 7))), isNull);
  });
}

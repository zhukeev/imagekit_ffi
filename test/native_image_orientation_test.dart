import 'dart:ffi';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:imagekit_ffi/src/ops/ops.dart';
import 'package:test/test.dart';

import 'support/output_fill.dart';
import 'support/png_file.dart';
import 'support/reference_transform.dart';

/// What sets a picture with each EXIF orientation upright.
const _upright = {
  1: TransformOp.none,
  2: TransformOp.hflip,
  3: TransformOp.rot180,
  4: TransformOp.vflip,
  5: TransformOp.transpose,
  6: TransformOp.rot90,
  7: TransformOp.transverse,
  8: TransformOp.rot270,
};

List<int> _u16(int v, bool big) =>
    big ? [v >> 8 & 255, v & 255] : [v & 255, v >> 8 & 255];

List<int> _u32(int v, bool big) {
  final le = [v & 255, v >> 8 & 255, v >> 16 & 255, v >> 24 & 255];
  return big ? le.reversed.toList() : le;
}

/// An Exif block: a TIFF structure whose one directory holds a width and
/// the orientation. [type] 3 is SHORT, as the standard has it; 4 is LONG.
List<int> _exif(int orientation, {bool big = false, int type = 3}) => [
  ...(big ? 'MM' : 'II').codeUnits,
  ..._u16(42, big),
  ..._u32(8, big), // the directory follows the header
  ..._u16(2, big), // two entries
  ..._u16(0x0100, big), ..._u16(3, big), ..._u32(1, big), // ImageWidth
  ..._u16(64, big), ..._u16(0, big),
  ..._u16(0x0112, big), ..._u16(type, big), ..._u32(1, big), // Orientation
  ...(type == 4 ? _u32(orientation, big) : [..._u16(orientation, big), 0, 0]),
  ..._u32(0, big), // no further directory
];

/// A JPEG segment with [marker] around [payload].
List<int> _segment(int marker, List<int> payload) => [
  0xFF,
  marker,
  ..._u16(payload.length + 2, true),
  ...payload,
];

/// [jpeg] with [segments] put in right after the start-of-image marker.
Uint8List _jpegWith(Uint8List jpeg, List<int> segments) => Uint8List.fromList([
  ...jpeg.sublist(0, 2),
  ...segments,
  ...jpeg.sublist(2),
]);

List<int> _exifSegment(List<int> exif) =>
    _segment(0xE1, [...'Exif'.codeUnits, 0, 0, ...exif]);

/// [png] with an eXIf chunk before its first IDAT, or before IEND.
Uint8List _pngWith(Uint8List png, List<int> exif, {bool atTheEnd = false}) {
  var at = 8;
  while (true) {
    final length = ByteData.sublistView(png).getUint32(at);
    final type = String.fromCharCodes(png, at + 4, at + 8);
    if (type == (atTheEnd ? 'IEND' : 'IDAT')) break;
    at += 12 + length;
  }
  return Uint8List.fromList([
    ...png.sublist(0, at),
    ...pngChunk('eXIf', exif),
    ...png.sublist(at),
  ]);
}

List<int> _riffChunk(String type, List<int> data) => [
  ...type.codeUnits,
  ..._u32(data.length, false),
  ...data,
  if (data.length.isOdd) 0,
];

/// [webp], a file with one image chunk, in the extended layout with an EXIF
/// chunk after the image.
Uint8List _webpWith(Uint8List webp, int width, int height, List<int> exif) {
  expect(String.fromCharCodes(webp, 12, 15), 'VP8', reason: 'a simple file');
  final body = [
    ...'WEBP'.codeUnits,
    ..._riffChunk('VP8X', [
      0x08, // an EXIF chunk follows
      0, 0, 0,
      ..._u32(width - 1, false).take(3),
      ..._u32(height - 1, false).take(3),
    ]),
    ...webp.sublist(12),
    ..._riffChunk('EXIF', exif),
  ];
  return Uint8List.fromList([
    ...'RIFF'.codeUnits,
    ..._u32(body.length, false),
    ...body,
  ]);
}

/// The orientation the parser reads from [bytes], called on a native copy of
/// exactly that many bytes.
int _orientationOf(List<int> bytes) {
  final data = malloc<Uint8>(bytes.isEmpty ? 1 : bytes.length);
  try {
    data.asTypedList(bytes.length).setAll(0, bytes);
    return opsExifOrientation(data, bytes.length);
  } finally {
    malloc.free(data);
  }
}

void main() {
  // Not square, and no two of its turns and flips look the same.
  const w = 24, h = 16;
  final random = Random(11);
  final rgb = Uint8List.fromList(
    List.generate(w * h * 3, (i) => (i ~/ 3 * 5 + random.nextInt(40)) & 255),
  );
  final jpeg = TurboJpeg().encode(rgb, w, h, pixelFormat: PixelFormat.rgb);
  final png = PngKit().encode(rgb, w, h, pixelFormat: PixelFormat.rgb);
  final webp = WebpKit(
    lossless: true,
  ).encode(rgb, w, h, pixelFormat: PixelFormat.rgb);

  /// Each format: its plain file and that file with an Exif block in it.
  final formats = <ImageFormat, (Uint8List, Uint8List Function(List<int>))>{
    ImageFormat.jpeg: (jpeg, (exif) => _jpegWith(jpeg, _exifSegment(exif))),
    ImageFormat.png: (png, (exif) => _pngWith(png, exif)),
    ImageFormat.webp: (webp, (exif) => _webpWith(webp, w, h, exif)),
  };

  group('decode sets the picture upright', () {
    for (final MapEntry(key: format, value: (plain, withExif))
        in formats.entries) {
      test(format.name, () {
        final stored = format.codec().decode(plain);
        for (final MapEntry(key: orientation, value: op) in _upright.entries) {
          for (final big in [false, true]) {
            final file = withExif(_exif(orientation, big: big));
            final reason = '$orientation, ${big ? 'big' : 'little'} endian';
            expect(format.codec().decode(file), stored, reason: reason);
            final want = referenceTransformRgba(stored, w, h, op: op);

            final (zeros, ones) = underBothFills(() {
              final image = NativeImage.decode(file);
              expect(
                (image.width, image.height),
                (want.width, want.height),
                reason: reason,
              );
              expect(image.orientation, 1, reason: reason);
              final bytes = image.toBytes(format: PixelFormat.rgba);
              image.dispose();
              return bytes;
            });
            expect(zeros, want.pixels, reason: reason);
            expect(ones, want.pixels, reason: reason);

            // Left as stored, then turned by hand.
            final image = NativeImage.decode(file, autoOrient: false);
            expect((image.width, image.height), (w, h), reason: reason);
            expect(image.orientation, orientation, reason: reason);
            expect(image.toBytes(format: PixelFormat.rgba), stored);
            final copy = image.clone();
            expect(copy.orientation, orientation, reason: reason);
            expect(image.autoOrient(), same(image));
            expect(image.orientation, 1, reason: reason);
            expect(image.toBytes(format: PixelFormat.rgba), want.pixels);
            image.autoOrient();
            expect(image.toBytes(format: PixelFormat.rgba), want.pixels);
            expect(
              copy.autoOrient().toBytes(format: PixelFormat.rgba),
              want.pixels,
            );
            image.dispose();
            copy.dispose();
          }
        }
      });
    }

    test('a file without the tag is upright', () {
      for (final format in ImageFormat.values) {
        final file = format.codec().encode(
          rgb,
          w,
          h,
          pixelFormat: PixelFormat.rgb,
        );
        expect(_orientationOf(file), 1, reason: format.name);
        final image = NativeImage.decode(file, autoOrient: false);
        expect(image.orientation, 1, reason: format.name);
        expect((image.width, image.height), (w, h), reason: format.name);
        image.dispose();
      }
      final made = NativeImage.fromPixels(rgb, w, h, format: PixelFormat.rgb);
      expect(made.orientation, 1);
      expect(made.autoOrient().toBytes(), rgb);
      made.dispose();
    });

    test('the other operations leave the orientation alone', () {
      final file = _jpegWith(jpeg, _exifSegment(_exif(6)));
      final image = NativeImage.decode(file, autoOrient: false);
      image.rotate180().crop(0, 0, 8, 6).resize(width: 4).toGray();
      expect(image.orientation, 6);
      image.autoOrient();
      expect((image.width, image.height, image.orientation), (3, 4, 1));
      image.dispose();
      expect(() => image.orientation, throwsStateError);
      expect(image.autoOrient, throwsStateError);
    });

    test('a smaller JPEG is asked for by its upright size', () {
      const bw = 64, bh = 48;
      final big = TurboJpeg().encode(
        Uint8List.fromList(List.generate(bw * bh * 3, (i) => i * 7 & 255)),
        bw,
        bh,
        pixelFormat: PixelFormat.rgb,
      );
      final onItsSide = _jpegWith(big, _exifSegment(_exif(6)));
      // Stored it is 64×48, and at 1/8 it is 8×6: wide enough for 7. On its
      // side it is 48×64 upright, and 6×8 would be too narrow.
      for (var orientation = 1; orientation <= 8; orientation++) {
        final file = _jpegWith(big, _exifSegment(_exif(orientation)));
        final image = NativeImage.decode(file, minWidth: 7);
        expect(
          (image.width, image.height),
          orientation < 5 ? (8, 6) : (12, 16),
          reason: '$orientation',
        );
        image.dispose();
      }
      final high = NativeImage.decode(onItsSide, minHeight: 7);
      expect((high.width, high.height), (6, 8));
      high.dispose();
      // Left as stored, the size asked for is that of the stored picture.
      final stored = NativeImage.decode(
        onItsSide,
        minWidth: 7,
        autoOrient: false,
      );
      expect((stored.width, stored.height, stored.orientation), (8, 6, 6));
      stored.dispose();
    });
  });

  group('where the tag is found', () {
    test('a JPEG: after other segments and fill bytes, first block wins', () {
      final xmp = _segment(
        0xE1,
        'http://ns.adobe.com/xap/1.0/\x00<x/>'.codeUnits,
      );
      final comment = _segment(0xFE, 'hello'.codeUnits);
      expect(
        _orientationOf(
          _jpegWith(jpeg, [
            ...xmp,
            ...comment,
            0xFF,
            0xFF,
            ..._exifSegment(_exif(5)),
          ]),
        ),
        5,
      );
      expect(
        _orientationOf(
          _jpegWith(jpeg, [
            ..._exifSegment(_exif(3)),
            ..._exifSegment(_exif(8)),
          ]),
        ),
        3,
      );
      // Behind the start of the image data nothing is looked for, even if
      // what stands there reads as a segment.
      expect(
        _orientationOf([
          0xFF, 0xD8, //
          ..._segment(0xDA, const []),
          ..._exifSegment(_exif(6)),
          0xFF, 0xD9,
        ]),
        1,
      );
      final end = jpeg.length - 2;
      expect(
        _orientationOf([
          ...jpeg.sublist(0, end),
          ..._exifSegment(_exif(6)),
          ...jpeg.sublist(end),
        ]),
        1,
      );
    });

    test('a PNG: before or after the image data', () {
      expect(_orientationOf(_pngWith(png, _exif(7))), 7);
      final late = _pngWith(png, _exif(7, big: true), atTheEnd: true);
      expect(_orientationOf(late), 7);
      final image = NativeImage.decode(late);
      expect((image.width, image.height), (h, w));
      image.dispose();
    });

    test('a WebP: with or without the JPEG prefix, after an odd chunk', () {
      expect(_orientationOf(_webpWith(webp, w, h, _exif(4))), 4);
      expect(
        _orientationOf(
          _webpWith(webp, w, h, [...'Exif'.codeUnits, 0, 0, ..._exif(4)]),
        ),
        4,
      );
      final odd = _webpWith(webp, w, h, _exif(2));
      final withOdd = Uint8List.fromList([
        ...odd.sublist(0, 30), // RIFF header and VP8X
        ..._riffChunk('ICCP', [1, 2, 3]),
        ...odd.sublist(30),
      ]);
      expect(_orientationOf(withOdd), 2);
    });

    test('a LONG value is read too', () {
      for (final big in [false, true]) {
        expect(
          _orientationOf(
            _jpegWith(jpeg, _exifSegment(_exif(8, big: big, type: 4))),
          ),
          8,
        );
      }
    });
  });

  group('a tag that cannot be trusted means upright', () {
    test('values outside 1 to 8', () {
      for (final value in [0, 9, 255, 65535]) {
        for (final withExif in formats.values.map((f) => f.$2)) {
          final file = withExif(_exif(value));
          expect(_orientationOf(file), 1, reason: '$value');
          final image = NativeImage.decode(file);
          expect((image.width, image.height, image.orientation), (w, h, 1));
          image.dispose();
        }
      }
    });

    test('a wrong type, count, byte order mark, magic number or offset', () {
      List<int> changed(void Function(List<int> exif) change) {
        final exif = _exif(6);
        change(exif);
        return _jpegWith(jpeg, _exifSegment(exif));
      }

      expect(_orientationOf(changed((_) {})), 6);
      expect(_orientationOf(changed((e) => e[24] = 2)), 1, reason: 'ASCII');
      expect(_orientationOf(changed((e) => e[26] = 2)), 1, reason: 'count 2');
      expect(_orientationOf(changed((e) => e[0] = 0x4A)), 1, reason: 'order');
      expect(_orientationOf(changed((e) => e[2] = 43)), 1, reason: 'magic');
      expect(_orientationOf(changed((e) => e[5] = 0x10)), 1, reason: 'offset');
      expect(_orientationOf(changed((e) => e[7] = 0xFF)), 1, reason: 'offset');
      // An entry count beyond the block: the entries that are there count.
      expect(_orientationOf(changed((e) => e[9] = 0xFF)), 6);
      expect(_orientationOf(changed((e) => e[8] = 1)), 1, reason: 'one entry');
    });

    test('every beginning of a file, and every damaged byte', () {
      for (final MapEntry(key: format, value: (_, withExif))
          in formats.entries) {
        final file = withExif(_exif(6, big: true));
        expect(_orientationOf(file), 6, reason: format.name);
        var found = false;
        for (var length = 0; length <= file.length; length++) {
          final got = _orientationOf(Uint8List.sublistView(file, 0, length));
          expect(got, anyOf(1, 6), reason: '${format.name} cut at $length');
          if (found) expect(got, 6, reason: '${format.name} cut at $length');
          found = got == 6;
        }
        for (var at = 0; at < file.length; at++) {
          for (final value in [0x00, 0xFF, file[at] ^ 0x10]) {
            final damaged = Uint8List.fromList(file)..[at] = value;
            expect(
              _orientationOf(damaged),
              inInclusiveRange(1, 8),
              reason: '${format.name} byte $at set to $value',
            );
          }
        }
      }
    });

    test('a cut file still fails in the decoder, not in the parser', () {
      final file = _jpegWith(jpeg, _exifSegment(_exif(6)));
      for (final length in [0, 3, 20, 40, 60]) {
        expect(
          () => NativeImage.decode(Uint8List.sublistView(file, 0, length)),
          throwsA(isA<ImageKitException>()),
          reason: 'cut at $length',
        );
      }
    });
  });

  group('in another isolate', () {
    test('a whole chain runs there and returns the bytes', () async {
      final file = _jpegWith(jpeg, _exifSegment(_exif(6)));
      Uint8List thumbnail(Uint8List bytes) {
        final image = NativeImage.decode(bytes, minWidth: 8);
        try {
          return image.resize(width: 8).encode(ImageFormat.png);
        } finally {
          image.dispose();
        }
      }

      final here = thumbnail(file);
      final there = await Isolate.run(() => thumbnail(file));
      expect(there, here);
      final header = PngKit().getHeader(there);
      expect((header.width, header.height), (8, 12));
    });
  });
}

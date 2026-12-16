import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/output_fill.dart';
import 'support/reference_transform.dart';

/// The three layouts a [NativeImage] keeps its pixels in.
const _kept = [PixelFormat.rgb, PixelFormat.rgba, PixelFormat.gray];

final _allFormats = PixelFormat.values
    .where((f) => f != PixelFormat.cmyk)
    .toList();

Uint8List _noise(int length, [int seed = 7]) {
  final random = Random(seed);
  return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
}

int _luma(int r, int g, int b) => (77 * r + 150 * g + 29 * b + 128) >> 8;

/// RGBA pixels written in [format], one pixel at a time: the reference the
/// native conversions are compared with.
Uint8List _fromRgba(Uint8List rgba, PixelFormat format) {
  final count = rgba.length ~/ 4;
  final bpp = format.bytesPerPixel;
  final out = Uint8List(count * bpp);
  for (var i = 0; i < count; i++) {
    final r = rgba[i * 4], g = rgba[i * 4 + 1], b = rgba[i * 4 + 2];
    final a = rgba[i * 4 + 3];
    out.setAll(i * bpp, switch (format) {
      PixelFormat.rgb => [r, g, b],
      PixelFormat.bgr => [b, g, r],
      PixelFormat.rgbx => [r, g, b, 255],
      PixelFormat.bgrx => [b, g, r, 255],
      PixelFormat.xbgr => [255, b, g, r],
      PixelFormat.xrgb => [255, r, g, b],
      PixelFormat.gray => [_luma(r, g, b)],
      PixelFormat.rgba => [r, g, b, a],
      PixelFormat.bgra => [b, g, r, a],
      PixelFormat.abgr => [a, b, g, r],
      PixelFormat.argb => [a, r, g, b],
      PixelFormat.cmyk => throw ArgumentError('no CMYK reference'),
    });
  }
  return out;
}

/// Pixels in one of the [_kept] layouts as RGBA; what has no alpha is opaque.
Uint8List _toRgba(Uint8List pixels, PixelFormat format) {
  if (format == PixelFormat.rgba) return Uint8List.fromList(pixels);
  final bpp = format.bytesPerPixel;
  final count = pixels.length ~/ bpp;
  final out = Uint8List(count * 4);
  for (var i = 0; i < count; i++) {
    final gray = format == PixelFormat.gray;
    out[i * 4] = pixels[i * bpp];
    out[i * 4 + 1] = pixels[gray ? i : i * bpp + 1];
    out[i * 4 + 2] = pixels[gray ? i : i * bpp + 2];
    out[i * 4 + 3] = 255;
  }
  return out;
}

/// The layout [NativeImage.fromPixels] keeps pixels given in [format] in.
PixelFormat _keptFor(PixelFormat format) => switch (format) {
  PixelFormat.gray => PixelFormat.gray,
  PixelFormat.rgba ||
  PixelFormat.bgra ||
  PixelFormat.abgr ||
  PixelFormat.argb => PixelFormat.rgba,
  _ => PixelFormat.rgb,
};

/// Runs [body] on a new picture of [rgba] kept in [format] and disposes it.
T _with<T>(
  Uint8List rgba,
  int width,
  int height,
  PixelFormat format,
  T Function(NativeImage image) body,
) {
  final image = NativeImage.fromPixels(
    _fromRgba(rgba, format),
    width,
    height,
    format: format,
  );
  try {
    return body(image);
  } finally {
    image.dispose();
  }
}

/// A codec from outside the package: it only has the list API.
class _ListCodec extends ImageCodec {
  Uint8List? pixels;
  int? width, height, quality;
  PixelFormat? pixelFormat;
  Subsampling? subsampling;

  @override
  String versionString() => 'test';

  @override
  Header getHeader(Uint8List data) => throw UnimplementedError();

  @override
  Uint8List decode(
    Uint8List data, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    int flags = Flags.none,
  }) => throw UnimplementedError();

  @override
  Uint8List encode(
    Uint8List pixels,
    int width,
    int height, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    Subsampling subsampling = Subsampling.s444,
    int quality = 90,
    int flags = Flags.none,
    int? pitchBytes,
  }) {
    this.pixels = pixels;
    this.width = width;
    this.height = height;
    this.pixelFormat = pixelFormat;
    this.subsampling = subsampling;
    this.quality = quality;
    return Uint8List.fromList([1, 2, 3]);
  }

  @override
  Uint8List transform(
    Uint8List data, {
    TransformOp op = TransformOp.none,
    int options = XformOptions.none,
    int cropX = 0,
    int cropY = 0,
    int cropW = 0,
    int cropH = 0,
    int flags = Flags.none,
  }) => throw UnimplementedError();
}

void main() {
  // The colours of the 37×23 picture the codec tests share. That one is
  // opaque; here every alpha value occurs, clear and opaque included.
  final fixture = File('test/fixtures/bmp/rgba32.rgba').readAsBytesSync();
  const fw = 37, fh = 23;
  for (var i = 0; i < fw * fh; i++) {
    fixture[i * 4 + 3] = (i * 7) & 0xFF;
  }

  group('decode', () {
    for (final format in ImageFormat.values) {
      test('${format.name} gives what the codec decodes', () {
        final codec = format.codec();
        final bytes = codec.encode(fixture, fw, fh);
        final pixelFormat = format == ImageFormat.jpeg
            ? PixelFormat.rgb
            : PixelFormat.rgba;
        final want = codec.decode(bytes, pixelFormat: pixelFormat);

        final (zeros, ones) = underBothFills(() {
          final image = NativeImage.decode(bytes);
          try {
            expect((image.width, image.height), (fw, fh));
            expect(image.format, pixelFormat);
            return image.toBytes();
          } finally {
            image.dispose();
          }
        });
        expect(zeros, want);
        expect(ones, want);

        final named = NativeImage.decode(bytes, format: format);
        expect(named.toBytes(), want);
        named.dispose();
      });
    }

    test('throws on bytes that are no image', () {
      expect(
        () => NativeImage.decode(Uint8List.fromList(List.filled(64, 0x41))),
        throwsA(isA<ImageKitException>()),
      );
      expect(
        () => NativeImage.decode(Uint8List(0)),
        throwsA(isA<ImageKitException>()),
      );
    });

    test('throws on a cut file and on the wrong format name', () {
      final png = PngKit().encode(fixture, fw, fh);
      expect(
        () => NativeImage.decode(Uint8List.sublistView(png, 0, 40)),
        throwsA(isA<ImageKitException>()),
      );
      expect(
        () => NativeImage.decode(png, format: ImageFormat.qoi),
        throwsA(isA<ImageKitException>()),
      );
    });
  });

  group('fromPixels', () {
    for (final format in _allFormats) {
      test('${format.name}, tight and padded rows', () {
        final kept = _keptFor(format);
        final source = _fromRgba(fixture, format);
        final want = _fromRgba(fixture, kept);

        final (zeros, ones) = underBothFills(() {
          final image = NativeImage.fromPixels(source, fw, fh, format: format);
          expect((image.width, image.height, image.format), (fw, fh, kept));
          final bytes = image.toBytes();
          image.dispose();
          return bytes;
        });
        expect(zeros, want);
        expect(ones, want);

        // Rows 5 bytes apart from one another, the gaps full of other values.
        final row = fw * format.bytesPerPixel, pitch = row + 5;
        final padded = _noise(pitch * fh, 3);
        for (var y = 0; y < fh; y++) {
          padded.setRange(y * pitch, y * pitch + row, source, y * row);
        }
        final image = NativeImage.fromPixels(
          padded,
          fw,
          fh,
          format: format,
          pitchBytes: pitch,
        );
        expect(image.toBytes(), want);
        image.dispose();
      });
    }

    test('copies the pixels', () {
      final source = Uint8List.fromList(fixture);
      final image = NativeImage.fromPixels(source, fw, fh);
      source.fillRange(0, source.length, 0);
      expect(image.toBytes(), fixture);
      image.dispose();
    });

    test('rejects sizes and buffers that do not fit', () {
      final px = Uint8List(4 * 4 * 4);
      expect(() => NativeImage.fromPixels(px, 0, 4), throwsArgumentError);
      expect(() => NativeImage.fromPixels(px, 4, -1), throwsArgumentError);
      expect(() => NativeImage.fromPixels(px, 4, 5), throwsArgumentError);
      expect(() => NativeImage.fromPixels(px, 5, 4), throwsArgumentError);
      expect(
        () => NativeImage.fromPixels(px, 1 << 15, 1 << 14),
        throwsArgumentError,
      );
      expect(
        () => NativeImage.fromPixels(px, 4, 4, pitchBytes: 15),
        throwsArgumentError,
      );
      expect(
        () => NativeImage.fromPixels(px, 4, 4, format: PixelFormat.cmyk),
        throwsArgumentError,
      );
    });
  });

  group('transform equals the reference loop', () {
    const sizes = [(1, 1), (1, 7), (7, 1), (3, 5), (64, 48), (257, 131)];
    for (final (w, h) in sizes) {
      final rgba = _noise(w * h * 4, w * 1000 + h);
      for (final format in _kept) {
        test('${w}x$h ${format.name}', () {
          for (final op in TransformOp.values) {
            final want = referenceTransformRgba(rgba, w, h, op: op);
            final (zeros, ones) = underBothFills(
              () => _with(rgba, w, h, format, (image) {
                expect(image.transform(op), same(image));
                expect((image.width, image.height), (want.width, want.height));
                expect(image.format, format);
                return image.toBytes();
              }),
            );
            final bytes = _fromRgba(want.pixels, format);
            expect(zeros, bytes, reason: op.name);
            expect(ones, bytes, reason: op.name);
          }
        });
      }
    }

    test('the named turns and flips', () {
      const w = 9, h = 5;
      final rgba = _noise(w * h * 4);
      final named = <TransformOp, NativeImage Function(NativeImage)>{
        TransformOp.rot90: (i) => i.rotate90(),
        TransformOp.rot180: (i) => i.rotate180(),
        TransformOp.rot270: (i) => i.rotate270(),
        TransformOp.hflip: (i) => i.flipHorizontal(),
        TransformOp.vflip: (i) => i.flipVertical(),
      };
      for (final MapEntry(key: op, value: call) in named.entries) {
        final want = referenceTransformRgba(rgba, w, h, op: op);
        _with(rgba, w, h, PixelFormat.rgba, (image) {
          expect(call(image), same(image));
          expect((image.width, image.height), (want.width, want.height));
          expect(image.toBytes(), want.pixels, reason: op.name);
        });
      }
    });

    test('a quarter turn is clockwise', () {
      // 2×1: red on the left, blue on the right. Turned clockwise, the left
      // pixel is on top.
      final image = NativeImage.fromPixels(
        Uint8List.fromList([255, 0, 0, 0, 0, 255]),
        2,
        1,
        format: PixelFormat.rgb,
      );
      image.rotate90();
      expect((image.width, image.height), (1, 2));
      expect(image.toBytes(), [255, 0, 0, 0, 0, 255]);
      image.rotate90();
      expect((image.width, image.height), (2, 1));
      expect(image.toBytes(), [0, 0, 255, 255, 0, 0]);
      image.dispose();
    });

    test('turns undo one another', () {
      const w = 31, h = 17;
      final rgba = _noise(w * h * 4);
      _with(rgba, w, h, PixelFormat.rgba, (image) {
        image.rotate90().rotate90().rotate90().rotate90();
        expect(image.toBytes(), rgba);
        image.rotate90().rotate270().rotate180().rotate180();
        expect(image.toBytes(), rgba);
        image.flipHorizontal().flipVertical().rotate180();
        expect(image.toBytes(), rgba);
        expect((image.width, image.height), (w, h));
      });
    });
  });

  group('crop', () {
    const w = 64, h = 48;
    final rgba = _noise(w * h * 4);

    test('equals the reference loop', () {
      const rects = [
        (0, 0, 1, 1),
        (w - 1, h - 1, 1, 1),
        (5, 3, 16, 10),
        (0, 7, w, 9),
        (11, 0, 13, h),
        (w - 7, h - 5, 7, 5),
      ];
      for (final (x, y, cw, ch) in rects) {
        final want = referenceTransformRgba(
          rgba,
          w,
          h,
          options: XformOptions.crop,
          cropX: x,
          cropY: y,
          cropW: cw,
          cropH: ch,
        );
        for (final format in _kept) {
          final (zeros, ones) = underBothFills(
            () => _with(rgba, w, h, format, (image) {
              expect(image.crop(x, y, cw, ch), same(image));
              expect(
                (image.width, image.height, image.format),
                (cw, ch, format),
              );
              return image.toBytes();
            }),
          );
          final bytes = _fromRgba(want.pixels, format);
          expect(zeros, bytes, reason: '$cw×$ch at ($x,$y) ${format.name}');
          expect(ones, bytes, reason: '$cw×$ch at ($x,$y) ${format.name}');
        }
      }
    });

    test('the whole picture is left as it is', () {
      _with(rgba, w, h, PixelFormat.rgba, (image) {
        image.crop(0, 0, w, h);
        expect((image.width, image.height), (w, h));
        expect(image.toBytes(), rgba);
      });
    });

    test('a rectangle outside the picture is refused and changes nothing', () {
      const maxInt = 0x7FFFFFFFFFFFFFFF;
      const bad = [
        (0, 0, 0, 1),
        (0, 0, 1, 0),
        (0, 0, -1, 4),
        (-1, 0, 4, 4),
        (0, -1, 4, 4),
        (0, 0, w + 1, h),
        (0, 0, w, h + 1),
        (1, 0, w, h),
        (0, 1, w, h),
        (w, 0, 1, 1),
        (0, h, 1, 1),
        (maxInt, 0, 1, 1),
        (0, 0, maxInt, 1),
        (2, 2, maxInt, maxInt),
      ];
      _with(rgba, w, h, PixelFormat.rgba, (image) {
        for (final (x, y, cw, ch) in bad) {
          expect(
            () => image.crop(x, y, cw, ch),
            throwsArgumentError,
            reason: '$cw×$ch at ($x,$y)',
          );
        }
        expect((image.width, image.height), (w, h));
        expect(image.toBytes(), rgba);
      });
    });
  });

  group('toGray', () {
    test('rgb becomes one byte of luma per pixel', () {
      final (zeros, ones) = underBothFills(
        () => _with(fixture, fw, fh, PixelFormat.rgb, (image) {
          expect(image.toGray(), same(image));
          expect(image.format, PixelFormat.gray);
          return image.toBytes();
        }),
      );
      expect(zeros, _fromRgba(fixture, PixelFormat.gray));
      expect(ones, zeros);
    });

    test('rgba keeps its alpha', () {
      final want = referenceTransformRgba(
        fixture,
        fw,
        fh,
        options: XformOptions.gray,
      );
      _with(fixture, fw, fh, PixelFormat.rgba, (image) {
        image.toGray();
        expect(image.format, PixelFormat.rgba);
        expect(image.toBytes(), want.pixels);
      });
    });

    test('gray stays as it is', () {
      _with(fixture, fw, fh, PixelFormat.gray, (image) {
        image.toGray();
        expect(image.format, PixelFormat.gray);
        expect(image.toBytes(), _fromRgba(fixture, PixelFormat.gray));
      });
    });
  });

  group('flatten', () {
    Uint8List over(Uint8List rgba, int background) {
      final bg = [
        background >> 16 & 255,
        background >> 8 & 255,
        background & 255,
      ];
      final out = Uint8List(rgba.length ~/ 4 * 3);
      for (var i = 0; i < rgba.length ~/ 4; i++) {
        final a = rgba[i * 4 + 3];
        for (var c = 0; c < 3; c++) {
          out[i * 3 + c] =
              (rgba[i * 4 + c] * a + bg[c] * (255 - a) + 127) ~/ 255;
        }
      }
      return out;
    }

    test('puts rgba on the background colour', () {
      for (final background in [0xFFFFFF, 0x000000, 0x1280F3]) {
        final (zeros, ones) = underBothFills(
          () => _with(fixture, fw, fh, PixelFormat.rgba, (image) {
            expect(image.flatten(background: background), same(image));
            expect(image.format, PixelFormat.rgb);
            return image.toBytes();
          }),
        );
        expect(zeros, over(fixture, background));
        expect(ones, zeros);
      }
    });

    test('white is the default; opaque and clear pixels come out exact', () {
      final image = NativeImage.fromPixels(
        Uint8List.fromList([10, 20, 30, 255, 10, 20, 30, 0]),
        2,
        1,
      );
      image.flatten();
      expect(image.toBytes(), [10, 20, 30, 255, 255, 255]);
      image.dispose();
    });

    test('a picture without alpha stays as it is', () {
      for (final format in [PixelFormat.rgb, PixelFormat.gray]) {
        _with(fixture, fw, fh, format, (image) {
          image.flatten(background: 0x123456);
          expect(image.format, format);
          expect(image.toBytes(), _fromRgba(fixture, format));
        });
      }
    });

    test('the background must be 0xRRGGBB', () {
      _with(fixture, fw, fh, PixelFormat.rgba, (image) {
        expect(() => image.flatten(background: -1), throwsArgumentError);
        expect(() => image.flatten(background: 0x1000000), throwsArgumentError);
        expect(image.format, PixelFormat.rgba);
      });
    });
  });

  group('toBytes', () {
    for (final kept in _kept) {
      test('from ${kept.name} to every format', () {
        final rgba = _toRgba(_fromRgba(fixture, kept), kept);
        _with(fixture, fw, fh, kept, (image) {
          for (final to in _allFormats) {
            final (zeros, ones) = underBothFills(
              () => image.toBytes(format: to),
            );
            expect(zeros, _fromRgba(rgba, to), reason: to.name);
            expect(ones, zeros, reason: to.name);
          }
          expect(
            () => image.toBytes(format: PixelFormat.cmyk),
            throwsArgumentError,
          );
        });
      });
    }

    test('gives a copy', () {
      _with(fixture, fw, fh, PixelFormat.rgba, (image) {
        final bytes = image.toBytes();
        bytes.fillRange(0, bytes.length, 0);
        expect(image.toBytes(), fixture);
      });
    });
  });

  group('encode', () {
    for (final format in ImageFormat.values) {
      test('${format.name} gives what the codec encodes', () {
        for (final kept in _kept) {
          _with(fixture, fw, fh, kept, (image) {
            final want = format.codec().encode(
              image.toBytes(),
              fw,
              fh,
              pixelFormat: kept,
              // The codec's own defaults, which the ImageCodec interface
              // does not spell the same for every codec.
              subsampling:
                  format == ImageFormat.jpeg || format == ImageFormat.webp
                  ? Subsampling.y420
                  : Subsampling.s444,
              quality: format == ImageFormat.avif ? 75 : 90,
              flags: format == ImageFormat.jpeg ? Flags.fastDct : Flags.none,
            );
            expect(image.encode(format), want, reason: kept.name);
            // Encoding leaves the picture alone.
            expect(image.encode(format), want, reason: kept.name);
            expect(image.toBytes(), _fromRgba(fixture, kept));
          });
        }
      });
    }

    test('passes quality and subsampling on', () {
      _with(fixture, fw, fh, PixelFormat.rgb, (image) {
        final rgb = image.toBytes();
        expect(
          image.encode(
            ImageFormat.jpeg,
            quality: 40,
            subsampling: Subsampling.s444,
          ),
          TurboJpeg().encode(
            rgb,
            fw,
            fh,
            pixelFormat: PixelFormat.rgb,
            quality: 40,
            subsampling: Subsampling.s444,
          ),
        );
        expect(
          image.encode(ImageFormat.webp, subsampling: Subsampling.s444),
          WebpKit().encode(
            rgb,
            fw,
            fh,
            pixelFormat: PixelFormat.rgb,
            subsampling: Subsampling.s444,
          ),
        );
        expect(
          image.encode(ImageFormat.avif, quality: 30),
          AvifCodec().encode(
            rgb,
            fw,
            fh,
            pixelFormat: PixelFormat.rgb,
            quality: 30,
          ),
        );
      });
    });

    test('encodeWith uses the settings of the codec it is given', () {
      _with(fixture, fw, fh, PixelFormat.rgba, (image) {
        final fast = WebpKit(method: 0);
        final got = image.encodeWith(fast, quality: 80);
        expect(got, fast.encode(fixture, fw, fh, quality: 80));
        expect(got, isNot(image.encode(ImageFormat.webp, quality: 80)));
      });
    });

    test('a codec from outside the package gets a list', () {
      _with(fixture, fw, fh, PixelFormat.rgb, (image) {
        final codec = _ListCodec();
        expect(image.encodeWith(codec), [1, 2, 3]);
        expect(codec.pixels, _fromRgba(fixture, PixelFormat.rgb));
        expect((codec.width, codec.height), (fw, fh));
        expect(codec.pixelFormat, PixelFormat.rgb);
        expect((codec.quality, codec.subsampling), (90, Subsampling.s444));

        image.encodeWith(codec, quality: 12, subsampling: Subsampling.y420);
        expect((codec.quality, codec.subsampling), (12, Subsampling.y420));
      });
    });

    test('a quality out of range is refused', () {
      _with(fixture, fw, fh, PixelFormat.rgb, (image) {
        for (final quality in [0, 101, -5]) {
          expect(
            () => image.encode(ImageFormat.jpeg, quality: quality),
            throwsArgumentError,
          );
        }
        expect(
          () => image.encode(ImageFormat.webp, quality: 101),
          throwsArgumentError,
        );
      });
    });
  });

  group('a chain', () {
    test('gives what the same steps give through lists', () {
      final png = PngKit().encode(fixture, fw, fh);

      final (zeros, ones) = underBothFills(() {
        final image = NativeImage.decode(png);
        try {
          image.rotate90().crop(2, 3, 15, 20).flatten(background: 0x204060);
          image.flipHorizontal().toGray();
          expect((image.width, image.height), (15, 20));
          expect(image.format, PixelFormat.gray);
          return image.encode(ImageFormat.png);
        } finally {
          image.dispose();
        }
      });
      expect(ones, zeros);

      // The same through the list API and the reference loop.
      final turned = referenceTransformRgba(
        PngKit().decode(png),
        fw,
        fh,
        op: TransformOp.rot90,
      );
      final cut = referenceTransformRgba(
        turned.pixels,
        turned.width,
        turned.height,
        op: TransformOp.hflip,
        options: XformOptions.crop,
        cropX: 2,
        cropY: 3,
        cropW: 15,
        cropH: 20,
      );
      final flat = Uint8List(15 * 20 * 4);
      const bg = [0x20, 0x40, 0x60];
      for (var i = 0; i < 15 * 20; i++) {
        final a = cut.pixels[i * 4 + 3];
        for (var c = 0; c < 3; c++) {
          flat[i * 4 + c] =
              (cut.pixels[i * 4 + c] * a + bg[c] * (255 - a) + 127) ~/ 255;
        }
        flat[i * 4 + 3] = 255;
      }
      final want = _fromRgba(flat, PixelFormat.gray);
      expect(PngKit().decode(zeros, pixelFormat: PixelFormat.gray), want);
    });

    test('a codec transform is the same chain', () {
      final bmp = BmpCodec().encode(fixture, fw, fh);
      final image = NativeImage.decode(bmp)..rotate270();
      expect(
        image.encode(ImageFormat.bmp),
        BmpCodec().transform(bmp, op: TransformOp.rot270),
      );
      image.dispose();
    });
  });

  group('clone and dispose', () {
    test('a clone has its own pixels', () {
      final (zeros, ones) = underBothFills(() {
        final image = NativeImage.fromPixels(fixture, fw, fh);
        final copy = image.clone();
        expect(
          (copy.width, copy.height, copy.format),
          (fw, fh, PixelFormat.rgba),
        );
        image.rotate90().toGray();
        expect(copy.toBytes(), fixture);
        image.dispose();
        expect(copy.toBytes(), fixture);

        copy.crop(1, 1, 5, 5);
        final bytes = copy.toBytes();
        copy.dispose();
        return bytes;
      });
      expect(ones, zeros);
    });

    test('dispose can be repeated; a disposed picture refuses the rest', () {
      final image = NativeImage.fromPixels(fixture, fw, fh);
      expect(image.isDisposed, isFalse);
      expect(image.toString(), 'NativeImage(37×23 rgba)');
      image.dispose();
      image.dispose();
      expect(image.isDisposed, isTrue);
      expect(image.toString(), 'NativeImage(disposed)');

      final calls = <String, void Function()>{
        'width': () => image.width,
        'height': () => image.height,
        'format': () => image.format,
        'transform': () => image.transform(TransformOp.none),
        'rotate90': image.rotate90,
        'rotate180': image.rotate180,
        'rotate270': image.rotate270,
        'flipHorizontal': image.flipHorizontal,
        'flipVertical': image.flipVertical,
        'crop': () => image.crop(0, 0, 1, 1),
        'toGray': image.toGray,
        'flatten': image.flatten,
        'encode': () => image.encode(ImageFormat.png),
        'encodeWith': () => image.encodeWith(_ListCodec()),
        'toBytes': image.toBytes,
        'clone': image.clone,
      };
      for (final MapEntry(key: name, value: call) in calls.entries) {
        expect(call, throwsStateError, reason: name);
      }
    });

    test('many buffers come and go', () {
      // Every quarter turn replaces the buffer; pictures left undisposed are
      // for the finalizer.
      for (var i = 0; i < 50; i++) {
        final image = NativeImage.fromPixels(fixture, fw, fh);
        for (var turn = 0; turn < 8; turn++) {
          image.rotate90();
        }
        expect(image.toBytes(), fixture);
        if (i.isEven) image.dispose();
      }
    });
  });
}

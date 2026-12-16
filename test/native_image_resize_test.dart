import 'dart:math';
import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/output_fill.dart';

Uint8List _noise(int length, [int seed = 7]) {
  final random = Random(seed);
  return Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
}

/// [width] × [height] pixels of one [colour].
Uint8List _flat(int width, int height, List<int> colour) {
  final out = Uint8List(width * height * colour.length);
  for (var i = 0; i < width * height; i++) {
    out.setAll(i * colour.length, colour);
  }
  return out;
}

/// A picture without hard edges: ramps and slow waves, opaque RGBA.
Uint8List _smooth(int width, int height) {
  final out = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      out[i] = (127.5 + 127.5 * sin(x / width * 2 * pi)).round();
      out[i + 1] = (127.5 + 127.5 * cos(y / height * 3 * pi)).round();
      out[i + 2] = ((x + y) * 255 / (width + height - 2)).round();
      out[i + 3] = 255;
    }
  }
  return out;
}

double _psnr(Uint8List a, Uint8List b) {
  expect(a.length, b.length);
  var error = 0.0;
  for (var i = 0; i < a.length; i++) {
    final d = a[i] - b[i];
    error += d * d;
  }
  if (error == 0) return double.infinity;
  return 10 * log(255 * 255 / (error / a.length)) / ln10;
}

PixelFormat _formatOf(int bytesPerPixel) => switch (bytesPerPixel) {
  1 => PixelFormat.gray,
  3 => PixelFormat.rgb,
  _ => PixelFormat.rgba,
};

/// Resizes [pixels] and returns the new pixels with their size. Runs twice,
/// over output buffers that start as zeros and as ones, and checks that
/// both give the same picture.
({Uint8List pixels, int width, int height}) _resize(
  Uint8List pixels,
  int width,
  int height, {
  int? toWidth,
  int? toHeight,
  ResizeFit fit = ResizeFit.fill,
  ResizeFilter filter = ResizeFilter.auto,
}) {
  final format = _formatOf(pixels.length ~/ (width * height));
  final (zeros, ones) = underBothFills(() {
    final image = NativeImage.fromPixels(pixels, width, height, format: format);
    try {
      expect(
        image.resize(
          width: toWidth,
          height: toHeight,
          fit: fit,
          filter: filter,
        ),
        same(image),
      );
      expect(image.format, format);
      return (
        pixels: image.toBytes(),
        width: image.width,
        height: image.height,
      );
    } finally {
      image.dispose();
    }
  });
  expect(ones.pixels, zeros.pixels);
  expect(
    zeros.pixels.length,
    zeros.width * zeros.height * format.bytesPerPixel,
  );
  return zeros;
}

void main() {
  group('the new size', () {
    test('one side given: the other keeps the proportions', () {
      // (width, height, to width, to height) -> size
      const cases = [
        ((400, 300, 51, null), (51, 38)), // 38.25
        ((400, 300, null, 38), (51, 38)), // 50.67
        ((3, 2, 2, null), (2, 1)), // 1.33
        ((100, 1, 10, null), (10, 1)), // 0.1: at least one pixel
        ((1, 100, null, 10), (1, 10)),
        ((1, 100, 3, null), (3, 300)),
        ((101, 50, 50, null), (50, 25)), // 24.75
        ((5, 3, 2, null), (2, 1)), // 1.2
        ((3, 5, null, 2), (1, 2)),
        ((2, 3, 1, null), (1, 2)), // 1.5 rounds up
      ];
      for (final ((w, h, toW, toH), want) in cases) {
        final got = _resize(_noise(w * h), w, h, toWidth: toW, toHeight: toH);
        expect((got.width, got.height), want, reason: '$w×$h to $toW×$toH');
      }
    });

    test('both sides given: fill, contain and cover', () {
      const cases = [
        ((400, 300, 100, 100, ResizeFit.fill), (100, 100)),
        ((400, 300, 100, 100, ResizeFit.contain), (100, 75)),
        ((300, 400, 100, 100, ResizeFit.contain), (75, 100)),
        ((400, 300, 100, 50, ResizeFit.contain), (67, 50)), // 66.67
        ((400, 300, 800, 800, ResizeFit.contain), (800, 600)),
        ((400, 300, 1, 500, ResizeFit.contain), (1, 1)), // 0.75
        ((400, 300, 400, 300, ResizeFit.contain), (400, 300)),
        ((400, 300, 100, 100, ResizeFit.cover), (100, 100)),
        ((400, 300, 100, 50, ResizeFit.cover), (100, 50)),
        ((400, 300, 50, 100, ResizeFit.cover), (50, 100)),
        ((400, 300, 800, 800, ResizeFit.cover), (800, 800)),
        ((400, 1, 3, 300, ResizeFit.cover), (3, 300)),
      ];
      for (final ((w, h, toW, toH, fit), want) in cases) {
        final got = _resize(
          _noise(w * h),
          w,
          h,
          toWidth: toW,
          toHeight: toH,
          fit: fit,
        );
        expect(
          (got.width, got.height),
          want,
          reason: '$w×$h to $toW×$toH ${fit.name}',
        );
      }
    });

    test('cover keeps the middle', () {
      const red = [255, 0, 0], green = [0, 255, 0], blue = [0, 0, 255];
      // Three bands side by side, then one above the other.
      final across = Uint8List(300 * 100 * 3);
      final down = Uint8List(100 * 300 * 3);
      for (var y = 0; y < 100; y++) {
        for (var x = 0; x < 300; x++) {
          final band = [red, green, blue][x ~/ 100];
          across.setAll((y * 300 + x) * 3, band);
          down.setAll((x * 100 + y) * 3, band);
        }
      }
      for (final filter in ResizeFilter.values) {
        for (final side in [100, 40, 150]) {
          expect(
            _resize(
              across,
              300,
              100,
              toWidth: side,
              toHeight: side,
              fit: ResizeFit.cover,
              filter: filter,
            ).pixels,
            _flat(side, side, green),
            reason: 'across, ${filter.name}, $side',
          );
          expect(
            _resize(
              down,
              100,
              300,
              toWidth: side,
              toHeight: side,
              fit: ResizeFit.cover,
              filter: filter,
            ).pixels,
            _flat(side, side, green),
            reason: 'down, ${filter.name}, $side',
          );
        }
      }
    });

    test('fill stretches', () {
      // Black beside white, made twice as high: each row is that pair.
      final got = _resize(
        Uint8List.fromList([0, 255]),
        2,
        1,
        toWidth: 2,
        toHeight: 2,
        filter: ResizeFilter.nearest,
      );
      expect(got.pixels, [0, 255, 0, 255]);
    });

    test('the size it has already: nothing changes', () {
      const w = 37, h = 23;
      final rgba = _noise(w * h * 4);
      for (final filter in ResizeFilter.values) {
        for (final fit in ResizeFit.values) {
          final image = NativeImage.fromPixels(rgba, w, h);
          image
            ..resize(width: w, filter: filter)
            ..resize(height: h, filter: filter)
            ..resize(width: w, height: h, fit: fit, filter: filter);
          expect((image.width, image.height), (w, h));
          expect(image.toBytes(), rgba);
          image.dispose();
        }
      }
    });
  });

  group('the pixels', () {
    test('one colour stays that colour, with every filter', () {
      const colours = [
        [137],
        [200, 31, 7],
        [200, 31, 7, 255],
        [200, 31, 7, 128],
      ];
      // Smaller, larger, odd proportions, and small enough for two passes.
      const sizes = [
        (64, 48, 16, 12),
        (16, 12, 64, 48),
        (64, 48, 13, 7),
        (200, 150, 20, 15),
        (9, 500, 7, 31),
      ];
      for (final colour in colours) {
        for (final (w, h, toW, toH) in sizes) {
          for (final filter in ResizeFilter.values) {
            final got = _resize(
              _flat(w, h, colour),
              w,
              h,
              toWidth: toW,
              toHeight: toH,
              filter: filter,
            );
            expect(
              got.pixels,
              _flat(toW, toH, colour),
              reason: '$colour $w×$h to $toW×$toH ${filter.name}',
            );
          }
        }
      }
    });

    test('one pixel enlarged; a line shrunk to one pixel', () {
      for (final filter in ResizeFilter.values) {
        expect(
          _resize(
            Uint8List.fromList([9, 80, 250, 77]),
            1,
            1,
            toWidth: 100,
            toHeight: 100,
            filter: filter,
          ).pixels,
          _flat(100, 100, [9, 80, 250, 77]),
          reason: filter.name,
        );
        expect(
          _resize(
            _flat(4000, 1, [9, 80, 250]),
            4000,
            1,
            toWidth: 1,
            toHeight: 1,
            filter: filter,
          ).pixels,
          [9, 80, 250],
          reason: filter.name,
        );
      }
      // The box filter gives the mean of the line.
      final line = _noise(4000);
      final mean = line.reduce((a, b) => a + b) / line.length;
      final got = _resize(
        line,
        4000,
        1,
        toWidth: 1,
        toHeight: 1,
        filter: ResizeFilter.box,
      );
      expect(got.pixels.single, closeTo(mean, 1));
    });

    test('nearest repeats pixels, box averages them', () {
      const w = 12, h = 7;
      final gray = _noise(w * h);
      final doubled = _resize(
        gray,
        w,
        h,
        toWidth: w * 2,
        filter: ResizeFilter.nearest,
      );
      expect((doubled.width, doubled.height), (w * 2, h * 2));
      for (var y = 0; y < h * 2; y++) {
        for (var x = 0; x < w * 2; x++) {
          expect(doubled.pixels[y * w * 2 + x], gray[(y ~/ 2) * w + x ~/ 2]);
        }
      }

      final halved = _resize(
        doubled.pixels,
        w * 2,
        h * 2,
        toWidth: w,
        filter: ResizeFilter.box,
      );
      expect(halved.pixels, gray, reason: 'the mean of four equal pixels');

      final big = _noise(24 * 14);
      final small = _resize(big, 24, 14, toWidth: 12, filter: ResizeFilter.box);
      for (var y = 0; y < 7; y++) {
        for (var x = 0; x < 12; x++) {
          final i = y * 2 * 24 + x * 2;
          final mean = (big[i] + big[i + 1] + big[i + 24] + big[i + 25]) / 4;
          expect(small.pixels[y * 12 + x], closeTo(mean, 0.75));
        }
      }
    });

    test('auto is bicubic when enlarging, mitchell when shrinking', () {
      const w = 40, h = 30;
      final rgb = _noise(w * h * 3);
      List<int> resized(int toW, ResizeFilter filter) =>
          _resize(rgb, w, h, toWidth: toW, filter: filter).pixels;

      expect(
        resized(100, ResizeFilter.auto),
        resized(100, ResizeFilter.bicubic),
      );
      expect(
        resized(25, ResizeFilter.auto),
        resized(25, ResizeFilter.mitchell),
      );
      expect(
        resized(11, ResizeFilter.auto),
        resized(11, ResizeFilter.mitchell),
        reason: 'under a quarter only from 10 pixels down',
      );
    });

    test('auto shrinks far in two passes, close to one of mitchell', () {
      const w = 640, h = 480;
      final rgba = _smooth(w, h);
      for (final toW in [160, 100, 64]) {
        final fast = _resize(rgba, w, h, toWidth: toW);
        final one = _resize(
          rgba,
          w,
          h,
          toWidth: toW,
          filter: ResizeFilter.mitchell,
        );
        expect(fast.pixels, isNot(one.pixels), reason: 'to $toW');
        expect(_psnr(fast.pixels, one.pixels), greaterThan(45), reason: '$toW');
      }
    });

    test('every filter is a different one', () {
      // On noise, shrunk by an odd factor, no two filters agree.
      final noise = _noise(40 * 30);
      final seen = <int>{};
      for (final filter in ResizeFilter.values) {
        if (filter == ResizeFilter.auto) continue;
        seen.add(
          Object.hashAll(
            _resize(noise, 40, 30, toWidth: 17, filter: filter).pixels,
          ),
        );
      }
      expect(seen, hasLength(ResizeFilter.values.length - 1));

      // A step from dark to light, enlarged: the cubic filters overshoot it,
      // bicubic more than mitchell; the others stay between the two values.
      const w = 16, h = 4;
      final step = Uint8List(w * h);
      for (var i = 0; i < w * h; i++) {
        step[i] = i % w < w ~/ 2 ? 60 : 180;
      }
      (int, int) range(ResizeFilter filter) {
        final got = _resize(step, w, h, toWidth: 56, filter: filter).pixels;
        return (got.reduce(min), got.reduce(max));
      }

      for (final filter in [
        ResizeFilter.nearest,
        ResizeFilter.box,
        ResizeFilter.bilinear,
      ]) {
        expect(range(filter), (60, 180), reason: filter.name);
      }
      final (cubicLow, cubicHigh) = range(ResizeFilter.bicubic);
      final (softLow, softHigh) = range(ResizeFilter.mitchell);
      expect(softLow, lessThan(60));
      expect(softHigh, greaterThan(180));
      expect(cubicLow, lessThan(softLow));
      expect(cubicHigh, greaterThan(softHigh));
    });

    test('the colour of clear pixels does not show at the edge', () {
      // Clear red on the left, opaque white on the right.
      const side = 64;
      final rgba = Uint8List(side * side * 4);
      for (var i = 0; i < side * side; i++) {
        rgba.setAll(
          i * 4,
          i % side < side ~/ 2 ? [255, 0, 0, 0] : [255, 255, 255, 255],
        );
      }
      for (final filter in ResizeFilter.values) {
        for (final to in [16, 23, 100]) {
          final got = _resize(rgba, side, side, toWidth: to, filter: filter);
          var visible = 0;
          for (var i = 0; i < to * to; i++) {
            final alpha = got.pixels[i * 4 + 3];
            if (alpha == 0) continue;
            visible++;
            expect(
              got.pixels.sublist(i * 4 + 1, i * 4 + 3),
              everyElement(greaterThanOrEqualTo(250)),
              reason: '${filter.name}, to $to, pixel $i, alpha $alpha',
            );
          }
          expect(visible, greaterThan(to * to ~/ 3));
        }
      }
    });

    test('an opaque picture stays opaque', () {
      const w = 64, h = 48;
      final rgba = _noise(w * h * 4);
      for (var i = 3; i < rgba.length; i += 4) {
        rgba[i] = 255;
      }
      for (final filter in ResizeFilter.values) {
        for (final toW in [150, 40, 9]) {
          final got = _resize(rgba, w, h, toWidth: toW, filter: filter);
          for (var i = 3; i < got.pixels.length; i += 4) {
            expect(got.pixels[i], 255, reason: '${filter.name}, to $toW');
          }
        }
      }
    });

    test('agrees with package:image', () {
      const w = 320, h = 240;
      final rgba = _smooth(w, h);
      final source = img.Image.fromBytes(
        width: w,
        height: h,
        bytes: rgba.buffer,
        numChannels: 4,
      );
      Uint8List theirs(int toW, int toH, img.Interpolation interpolation) => img
          .copyResize(
            source,
            width: toW,
            height: toH,
            interpolation: interpolation,
          )
          .getBytes(order: img.ChannelOrder.rgba);

      // Shrinking by a whole factor, both average the same pixels.
      final box = _resize(rgba, w, h, toWidth: 80, filter: ResizeFilter.box);
      expect(
        _psnr(box.pixels, theirs(80, 60, img.Interpolation.average)),
        greaterThan(45),
      );
      // The other filters are not the same kernels; on a smooth picture the
      // results are still the same picture.
      for (final filter in ResizeFilter.values) {
        final small = _resize(rgba, w, h, toWidth: 80, filter: filter);
        expect(
          _psnr(small.pixels, theirs(80, 60, img.Interpolation.average)),
          greaterThan(40),
          reason: 'shrinking, ${filter.name}',
        );
        if (filter == ResizeFilter.nearest || filter == ResizeFilter.box) {
          continue; // blocky when enlarging; package:image has no such mode
        }
        final large = _resize(rgba, w, h, toWidth: 480, filter: filter);
        expect(
          _psnr(large.pixels, theirs(480, 360, img.Interpolation.linear)),
          greaterThan(40),
          reason: 'enlarging, ${filter.name}',
        );
      }
    });
  });

  group('arguments', () {
    test('a size is needed, positive and within 2^28 pixels', () {
      const w = 20, h = 10;
      final rgba = _noise(w * h * 4);
      final image = NativeImage.fromPixels(rgba, w, h);
      final bad = <void Function()>[
        () => image.resize(),
        () => image.resize(width: 0),
        () => image.resize(height: 0),
        () => image.resize(width: -3),
        () => image.resize(width: 5, height: -1),
        () => image.resize(width: (1 << 28) + 1),
        () => image.resize(width: 1 << 15, height: 1 << 14),
        () => image.resize(width: 1 << 28), // 2^28 × 2^27
        () => image.resize(height: 1 << 28),
        () => image.resize(width: 1 << 62, height: 4),
        () =>
            image.resize(width: 1 << 20, height: 1 << 20, fit: ResizeFit.cover),
      ];
      for (final (i, call) in bad.indexed) {
        expect(call, throwsArgumentError, reason: 'case $i');
      }
      expect((image.width, image.height), (w, h));
      expect(image.toBytes(), rgba);
      image.dispose();
      expect(() => image.resize(width: 5), throwsStateError);
    });

    test('the largest size is allowed', () {
      // 2^28 pixels of gray: 256 MB, so only the arithmetic is checked, on a
      // picture that already has the size.
      final image = NativeImage.fromPixels(
        Uint8List(4),
        4,
        1,
        format: PixelFormat.gray,
      );
      image.resize(width: 1 << 14, height: 1 << 10, fit: ResizeFit.fill);
      expect((image.width, image.height), (1 << 14, 1 << 10));
      image.dispose();
    });
  });

  group('decode at a reduced size', () {
    const w = 64, h = 48;
    final jpeg = TurboJpeg().encode(_smooth(w, h), w, h);

    test('a JPEG is decoded at the smallest scale that is large enough', () {
      // (minWidth, minHeight) -> scale
      const cases = [
        ((0, 0), JpegScale.full),
        ((8, 6), JpegScale.eighth),
        ((1, 1), JpegScale.eighth),
        ((9, 0), JpegScale.quarter),
        ((0, 7), JpegScale.quarter),
        ((16, 12), JpegScale.quarter),
        ((17, 0), JpegScale.half),
        ((16, 13), JpegScale.half),
        ((32, 24), JpegScale.half),
        ((33, 1), JpegScale.full),
        ((64, 48), JpegScale.full),
        ((1000, 1000), JpegScale.full),
      ];
      for (final ((minW, minH), scale) in cases) {
        final want = TurboJpeg().decodeScaled(
          jpeg,
          scale: scale,
          pixelFormat: PixelFormat.rgb,
        );
        final (zeros, ones) = underBothFills(() {
          final image = NativeImage.decode(
            jpeg,
            minWidth: minW,
            minHeight: minH,
          );
          expect(
            (image.width, image.height),
            (want.width, want.height),
            reason: 'at least $minW×$minH',
          );
          final bytes = image.toBytes();
          image.dispose();
          return bytes;
        });
        expect(zeros, want.pixels, reason: 'at least $minW×$minH');
        expect(ones, want.pixels);
      }
    });

    test('the other formats decode at full size', () {
      final rgba = _smooth(w, h);
      for (final format in ImageFormat.values) {
        if (format == ImageFormat.jpeg) continue;
        final bytes = format.codec().encode(rgba, w, h);
        final image = NativeImage.decode(bytes, minWidth: 8, minHeight: 6);
        expect((image.width, image.height), (w, h), reason: format.name);
        image.dispose();
      }
    });

    test('a negative size is refused', () {
      expect(() => NativeImage.decode(jpeg, minWidth: -1), throwsArgumentError);
      expect(
        () => NativeImage.decode(jpeg, minHeight: -1),
        throwsArgumentError,
      );
    });

    test('decode small, then resize to the exact size', () {
      final image = NativeImage.decode(jpeg, minWidth: 20)..resize(width: 20);
      expect((image.width, image.height), (20, 15));
      final direct = NativeImage.decode(jpeg)..resize(width: 20);
      // Not the same pixels, but the same picture.
      expect(_psnr(image.toBytes(), direct.toBytes()), greaterThan(40));
      image.dispose();
      direct.dispose();
    });
  });
}

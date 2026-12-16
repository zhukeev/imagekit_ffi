import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

/// `Isolate.run` hands its result over to the caller without copying it,
/// and the isolate that made it is gone by then. Whatever this package
/// returns has to survive that: `Isolate.run` and Flutter's `compute` are
/// how image work is kept off the main isolate.
///
/// A list that is a view of native memory with a finalizer does not: the
/// finalizer runs when the isolate exits, and the caller is left with a
/// list over freed memory.
void main() {
  final rgba = File('test/fixtures/bmp/rgba32.rgba').readAsBytesSync();
  const w = 37, h = 23;

  for (final format in ImageFormat.values) {
    test('${format.name}: encode, decode and transform', () async {
      final file = format.codec().encode(rgba, w, h);
      expect(
        await Isolate.run(() => format.codec().encode(rgba, w, h)),
        file,
        reason: 'encode',
      );
      for (final pixelFormat in [PixelFormat.rgba, PixelFormat.rgb]) {
        expect(
          await Isolate.run(
            () => format.codec().decode(file, pixelFormat: pixelFormat),
          ),
          format.codec().decode(file, pixelFormat: pixelFormat),
          reason: 'decode to ${pixelFormat.name}',
        );
      }
      expect(
        await Isolate.run(
          () => format.codec().transform(file, op: TransformOp.rot90),
        ),
        format.codec().transform(file, op: TransformOp.rot90),
        reason: 'transform',
      );
    });
  }

  final animated = <String, AnimatedCodec Function()>{
    'gif': GifCodec.new,
    'webp': WebpKit.new,
    'avif': AvifCodec.new,
    'jxl': JxlCodec.new,
  };
  for (final MapEntry(key: name, value: create) in animated.entries) {
    test('$name: animation', () async {
      final animation = ImageAnimation(
        width: w,
        height: h,
        frames: [
          AnimationFrame(rgba, const Duration(milliseconds: 40)),
          AnimationFrame(
            Uint8List.fromList(rgba.reversed.toList()),
            const Duration(milliseconds: 60),
          ),
        ],
      );
      final file = create().encodeAnimation(animation);
      expect(
        await Isolate.run(() => create().encodeAnimation(animation)),
        file,
        reason: 'encode',
      );
      final here = create().decodeAnimation(file);
      final there = await Isolate.run(() => create().decodeAnimation(file));
      expect(there.frames, hasLength(here.frames.length));
      for (final (i, frame) in there.frames.indexed) {
        expect(frame.rgba, here.frames[i].rgba, reason: 'frame $i');
        expect(frame.duration, here.frames[i].duration);
      }
    });
  }

  test('jpeg: decode at a reduced size, and through JPEG XL', () async {
    final jpeg = TurboJpeg().encode(rgba, w, h);
    final here = TurboJpeg().decodeScaled(jpeg, scale: JpegScale.half);
    final there = await Isolate.run(
      () => TurboJpeg().decodeScaled(jpeg, scale: JpegScale.half),
    );
    expect(there.pixels, here.pixels);

    final jxl = JxlCodec().fromJpeg(jpeg);
    expect(await Isolate.run(() => JxlCodec().fromJpeg(jpeg)), jxl);
    expect(await Isolate.run(() => JxlCodec().toJpeg(jxl)), jpeg);
  });

  test('transformRgba', () async {
    final here = transformRgba(rgba, w, h, op: TransformOp.rot270);
    final there = await Isolate.run(
      () => transformRgba(rgba, w, h, op: TransformOp.rot270),
    );
    expect(there.pixels, here.pixels);
  });

  test('NativeImage: the bytes it gives', () async {
    Uint8List pixels(Uint8List source) {
      final image = NativeImage.fromPixels(source, w, h);
      try {
        return image.rotate90().toBytes(format: PixelFormat.bgra);
      } finally {
        image.dispose();
      }
    }

    Uint8List encoded(Uint8List source) {
      final image = NativeImage.fromPixels(source, w, h);
      try {
        return image.resize(width: 16).encode(ImageFormat.webp);
      } finally {
        image.dispose();
      }
    }

    expect(await Isolate.run(() => pixels(rgba)), pixels(rgba));
    expect(await Isolate.run(() => encoded(rgba)), encoded(rgba));
  });

  test('a result is still good after a garbage collection', () async {
    // The list is used long after the isolate that made it is gone.
    final png = PngKit().encode(rgba, w, h);
    final there = await Isolate.run(() => PngKit().decode(png));
    final churn = <Uint8List>[];
    for (var i = 0; i < 200; i++) {
      churn.add(Uint8List(1 << 16)..fillRange(0, 1 << 16, i));
      if (churn.length > 8) churn.removeAt(0);
    }
    expect(there, PngKit().decode(png));
    expect(churn, isNotEmpty);
  });
}

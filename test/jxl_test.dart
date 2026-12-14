import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/animation_conformance.dart';
import 'support/conformance.dart';

/// Fixtures were made with cjxl 0.11.1 (Homebrew) and their references
/// decoded with djxl; lossy ones differ slightly between libjxl versions.
void main() {
  codecConformance(
    'jxl',
    JxlCodec.new,
    fixtures: {
      for (final name in [
        'rgba_lossless',
        'rgb_d1',
        'gray_lossless',
        'from_jpeg',
      ])
        'jxl/$name.jxl': 'jxl/$name.rgba',
    },
    lossless: false,
    tolerance: 4,
  );
  // cjxl drops the loop count of APNG and GIF input, so the fixture loops
  // forever; the loop round-trip is checked below.
  animationConformance(
    'jxl',
    JxlCodec.new,
    fixture: 'jxl/anim.jxl',
    reference: 'jxl/anim.rgba',
    loopCount: 0,
    encode: (codec, a) => (codec as JxlCodec).encodeAnimation(a, quality: 100),
  );

  final jxl = JxlCodec();
  final rgba = File('test/fixtures/bmp/rgba32.rgba').readAsBytesSync();
  const w = 37, h = 23;

  Uint8List translucent() {
    final t = Uint8List.fromList(rgba);
    for (var i = 3; i < t.length; i += 4) {
      t[i] = (i * 7) & 0xFF;
    }
    return t;
  }

  test('lossless fixtures decode exactly', () {
    for (final name in ['rgba_lossless', 'gray_lossless']) {
      final got = jxl.decode(
        File('test/fixtures/jxl/$name.jxl').readAsBytesSync(),
      );
      expect(got, File('test/fixtures/jxl/$name.rgba').readAsBytesSync());
    }
  });

  test('quality 100 is lossless for RGBA, RGB and gray', () {
    final t = translucent();
    expect(jxl.decode(jxl.encode(t, w, h, quality: 100)), t);
    for (final pf in [PixelFormat.rgb, PixelFormat.gray]) {
      final px = jxl.decode(jxl.encode(rgba, w, h), pixelFormat: pf);
      final enc = jxl.encode(px, w, h, pixelFormat: pf, quality: 100);
      expect(jxl.decode(enc, pixelFormat: pf), px, reason: '$pf');
    }
  });

  test('lower quality gives smaller files', () {
    final q90 = jxl.encode(rgba, w, h).length;
    final q50 = jxl.encode(rgba, w, h, quality: 50).length;
    expect(q50, lessThan(q90));
  });

  test('alpha channel only when some pixel is not opaque', () {
    final opaque = jxl.encode(rgba, w, h, quality: 100);
    final alpha = jxl.encode(translucent(), w, h, quality: 100);
    expect(opaque.length, lessThan(alpha.length));
  });

  test('effort and threads are accepted', () {
    final fast = JxlCodec(effort: 1, threads: 1);
    expect(fast.decode(fast.encode(rgba, w, h, quality: 100)), rgba);
  });

  test('loop count is total plays and round-trips', () {
    for (final loops in [0, 1, 2, 5]) {
      final anim = ImageAnimation(
        width: w,
        height: h,
        loopCount: loops,
        frames: [
          AnimationFrame(rgba, const Duration(milliseconds: 40)),
          AnimationFrame(translucent(), const Duration(milliseconds: 60)),
        ],
      );
      final out = jxl.decodeAnimation(jxl.encodeAnimation(anim, quality: 100));
      expect(out.loopCount, loops);
      expect(out.frames.map((f) => f.rgba), [rgba, translucent()]);
      expect(out.frames.map((f) => f.duration.inMilliseconds), [40, 60]);
    }
  });

  group('JPEG recompression', () {
    final jpg = File('test/fixtures/jxl/photo.jpg').readAsBytesSync();

    test('fromJpeg → toJpeg gives the original bytes', () {
      expect(jxl.toJpeg(jxl.fromJpeg(jpg)), jpg);
    });

    test('rebuilds the JPEG from a cjxl file', () {
      final cjxl = File('test/fixtures/jxl/from_jpeg.jxl').readAsBytesSync();
      expect(jxl.toJpeg(cjxl), jpg);
    });

    test('a recompressed JPEG decodes to the same pixels as the JPEG', () {
      final viaJxl = jxl.decode(jxl.fromJpeg(jpg));
      final viaJpeg = TurboJpeg().decode(jpg);
      var diff = 0;
      for (var i = 0; i < viaJxl.length; i++) {
        diff += (viaJxl[i] - viaJpeg[i]).abs();
      }
      expect(diff / viaJxl.length, lessThan(1.5));
    });

    test('toJpeg rejects files without JPEG reconstruction data', () {
      expect(
        () => jxl.toJpeg(jxl.encode(rgba, w, h)),
        throwsA(isA<JxlException>()),
      );
    });

    test('fromJpeg rejects non-JPEG input', () {
      expect(
        () => jxl.fromJpeg(Uint8List.fromList(List.filled(64, 7))),
        throwsA(isA<JxlException>()),
      );
    });
  });
}

import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/animation_conformance.dart';
import 'support/conformance.dart';

void main() {
  codecConformance(
    'avif',
    AvifCodec.new,
    fixtures: {
      for (final name in ['rgb420', 'rgba444', 'gray', 'rgb10'])
        'avif/$name.avif': 'avif/$name.rgba',
    },
    lossless: false,
    tolerance: 4,
  );
  animationConformance(
    'avif',
    AvifCodec.new,
    fixture: 'avif/anim.avif',
    reference: 'avif/anim.rgba',
    encode: (codec, a) => (codec as AvifCodec).encodeAnimation(a, quality: 100),
  );

  final avif = AvifCodec();
  final rgba = File('test/fixtures/bmp/rgba32.rgba').readAsBytesSync();
  const w = 37, h = 23;

  test('quality 100 is lossless, with and without alpha', () {
    expect(avif.decode(avif.encode(rgba, w, h, quality: 100)), rgba);
    final rgb = avif.decode(
      avif.encode(rgba, w, h, quality: 100),
      pixelFormat: PixelFormat.rgb,
    );
    final enc = avif.encode(
      rgb,
      w,
      h,
      pixelFormat: PixelFormat.rgb,
      quality: 100,
    );
    expect(avif.decode(enc, pixelFormat: PixelFormat.rgb), rgb);
  });

  test('lower quality and chroma subsampling give smaller files', () {
    final q90 = avif.encode(rgba, w, h, quality: 90).length;
    final q50 = avif.encode(rgba, w, h, quality: 50).length;
    final s420 = avif
        .encode(rgba, w, h, quality: 90, subsampling: Subsampling.y420)
        .length;
    expect(q50, lessThan(q90));
    expect(s420, lessThan(q90));
  });

  test('alpha plane only when some pixel is not opaque', () {
    final translucent = Uint8List.fromList(rgba);
    for (var i = 3; i < translucent.length; i += 4) {
      translucent[i] = (i * 7) & 0xFF;
    }
    final opaque = avif.encode(rgba, w, h, quality: 100);
    final alpha = avif.encode(translucent, w, h, quality: 100);
    expect(opaque.length, lessThan(alpha.length));
    expect(avif.decode(alpha), translucent);
  });

  test('speed and threads are accepted', () {
    final fast = AvifCodec(speed: 10, threads: 1);
    final out = fast.decode(fast.encode(rgba, w, h, quality: 100));
    expect(out, rgba);
  });

  test('alpha in a later frame survives an opaque first frame', () {
    final translucent = Uint8List.fromList(rgba);
    for (var i = 3; i < translucent.length; i += 4) {
      translucent[i] = (i * 7) & 0xFF;
    }
    final anim = ImageAnimation(
      width: w,
      height: h,
      frames: [
        AnimationFrame(rgba, const Duration(milliseconds: 50)),
        AnimationFrame(translucent, const Duration(milliseconds: 50)),
      ],
    );
    final out = avif.decodeAnimation(avif.encodeAnimation(anim, quality: 100));
    expect(out.frames.map((f) => f.rgba), [rgba, translucent]);
  });
}

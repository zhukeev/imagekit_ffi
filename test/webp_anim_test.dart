import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/animation_conformance.dart';

void main() {
  animationConformance(
    'webp',
    WebpKit.new,
    fixture: 'webp/anim.webp',
    reference: 'webp/anim.rgba',
    encode: (c, a) => (c as WebpKit).encodeAnimation(a, lossless: true),
  );

  final webp = WebpKit();

  test('lossy animation stays close to the source', () {
    final frames = [
      for (var i = 0; i < 4; i++)
        AnimationFrame(
          Uint8List(16 * 16 * 4)..fillRange(0, 16 * 16 * 4, 60 * i + 20),
          const Duration(milliseconds: 50),
        ),
    ];
    final anim = ImageAnimation(width: 16, height: 16, frames: frames);
    final out = webp.decodeAnimation(webp.encodeAnimation(anim, quality: 80));
    expect(out.frames.length, 4);
    expect(out.loopCount, 0);
    for (final (i, f) in out.frames.indexed) {
      final want = 60 * i + 20;
      expect((f.rgba[0] - want).abs(), lessThan(8), reason: 'frame $i');
    }
  });

  test('a still WebP decodes to one frame', () {
    final rgba = Uint8List(8 * 8 * 4)..fillRange(0, 8 * 8 * 4, 200);
    final anim = webp.decodeAnimation(webp.encode(rgba, 8, 8));
    expect(anim.frames.length, 1);
    expect((anim.width, anim.height), (8, 8));
  });

  test('rejects quality out of range', () {
    final anim = ImageAnimation(
      width: 1,
      height: 1,
      frames: [AnimationFrame(Uint8List(4), Duration.zero)],
    );
    expect(() => webp.encodeAnimation(anim, quality: 101), throwsRangeError);
  });
}

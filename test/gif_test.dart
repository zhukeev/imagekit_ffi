import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

import 'support/animation_conformance.dart';
import 'support/conformance.dart';

void main() {
  // Photos have more than 256 colours, so a first encode is quantised.
  codecConformance(
    'gif',
    GifCodec.new,
    fixtures: {'gif/still.gif': 'gif/still.rgba'},
    lossless: false,
    tolerance: 4,
  );
  animationConformance(
    'gif',
    GifCodec.new,
    fixture: 'gif/anim.gif',
    reference: 'gif/anim.rgba',
  );

  final gif = GifCodec();

  test('<= 256 colours round-trip exactly', () {
    final still = File('test/fixtures/gif/still.rgba').readAsBytesSync();
    expect(gif.decode(gif.encode(still, 37, 23)), still);
  });

  test('alpha below 128 becomes transparent, the rest opaque', () {
    final px = Uint8List.fromList([
      ...[10, 20, 30, 0], ...[10, 20, 30, 127], //
      ...[40, 50, 60, 128], ...[70, 80, 90, 255],
    ]);
    final out = gif.decode(gif.encode(px, 2, 2));
    expect(out[3], 0);
    expect(out[7], 0);
    expect(out.sublist(8), [40, 50, 60, 255, 70, 80, 90, 255]);
  });

  test('loop count is total plays and survives a GIF round-trip', () {
    for (final loops in [0, 1, 2, 5]) {
      final anim = ImageAnimation(
        width: 2,
        height: 2,
        loopCount: loops,
        frames: [
          for (var i = 0; i < 2; i++)
            AnimationFrame(
              Uint8List(16)..fillRange(0, 16, 100 * i + 50),
              const Duration(milliseconds: 40),
            ),
        ],
      );
      expect(
        gif.decodeAnimation(gif.encodeAnimation(anim)).loopCount,
        loops,
        reason: 'loopCount $loops',
      );
    }
  });

  test('a frame outside the canvas with disposal 2 is ignored safely', () {
    // Regression (found by fuzzing): clipping such a frame gave a negative
    // width, and "restore to background" then cleared memory out of bounds.
    List<int> frame(int left) => [
      0x21, 0xF9, 0x04, 0x08, 0x0A, 0x00, 0xFF, 0x00, // GCE: disposal 2
      0x2C, left & 255, left >> 8, 0, 0, 1, 0, 1, 0, 0x00, // 1×1 at (left,0)
      0x02, 0x02, 0x44, 0x01, 0x00, // LZW: one pixel of index 0
    ];
    final bytes = Uint8List.fromList([
      ...'GIF89a'.codeUnits,
      4, 0, 4, 0, 0x80, 0, 0, // 4×4, global colour table of 2
      255, 0, 0, 0, 0, 255, //
      ...frame(0),
      ...frame(100),
      0x3B,
    ]);
    final anim = gif.decodeAnimation(bytes);
    expect(anim.frames.length, 2);
    expect(anim.frames[0].rgba.sublist(0, 4), [255, 0, 0, 255]);
  });

  test('a truncated animation keeps its complete frames', () {
    final bytes = File('test/fixtures/gif/anim.gif').readAsBytesSync();
    // Cut inside the last frame's image data.
    final cut = Uint8List.sublistView(bytes, 0, bytes.length - 20);
    final anim = gif.decodeAnimation(cut);
    expect(anim.frames.length, inInclusiveRange(1, 2));
  });

  test('GIF → animated WebP keeps frames, timing and loops', () {
    final anim = gif.decodeAnimation(
      File('test/fixtures/gif/anim.gif').readAsBytesSync(),
    );
    final webp = WebpKit();
    final back = webp.decodeAnimation(
      webp.encodeAnimation(anim, lossless: true),
    );
    expect(back.loopCount, anim.loopCount);
    expect(
      back.frames.map((f) => f.duration),
      anim.frames.map((f) => f.duration),
    );
    for (final (i, f) in back.frames.indexed) {
      expect(f.rgba, anim.frames[i].rgba, reason: 'frame $i');
    }
  });
}

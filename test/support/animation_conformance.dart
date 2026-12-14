import 'dart:io';
import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart';
import 'package:test/test.dart';

/// Checks shared by animated codecs. [fixture] is a 3-frame, 37×23
/// animation with durations 100/200/300 ms that plays [loopCount] times
/// (2 unless the tool that made it cannot store a loop count), and
/// [reference] its frames as decoded by an independent decoder
/// (concatenated RGBA).
void animationConformance(
  String name,
  AnimatedCodec Function() create, {
  required String fixture,
  required String reference,
  int loopCount = 2,
  bool exact = true,
  int maxColorError = 0,
  Uint8List Function(AnimatedCodec codec, ImageAnimation animation)? encode,
}) {
  group('$name animation', () {
    final codec = create();
    const w = 37, h = 23, frameBytes = w * h * 4;

    test('decodes frames, durations and loop count like the reference', () {
      final anim = codec.decodeAnimation(
        File('test/fixtures/$fixture').readAsBytesSync(),
      );
      final ref = File('test/fixtures/$reference').readAsBytesSync();
      expect((anim.width, anim.height), (w, h));
      expect(anim.loopCount, loopCount);
      expect(anim.frames.map((f) => f.duration.inMilliseconds), [
        100,
        200,
        300,
      ]);
      for (final (i, f) in anim.frames.indexed) {
        final want = Uint8List.sublistView(
          ref,
          i * frameBytes,
          (i + 1) * frameBytes,
        );
        _expectFrame(f.rgba, want, exact, maxColorError, 'frame $i');
      }
    });

    test('encode → decode round-trip', () {
      final src = codec.decodeAnimation(
        File('test/fixtures/$fixture').readAsBytesSync(),
      );
      final bytes = encode != null
          ? encode(codec, src)
          : codec.encodeAnimation(src);
      final again = codec.decodeAnimation(bytes);
      expect(again.frames.length, src.frames.length);
      expect(again.loopCount, src.loopCount);
      for (final (i, f) in again.frames.indexed) {
        expect(f.duration, src.frames[i].duration, reason: 'frame $i');
        _expectFrame(
          f.rgba,
          src.frames[i].rgba,
          exact,
          maxColorError,
          'frame $i',
        );
      }
    });

    test('decoded frames stay valid after the decoder returns', () {
      final frames = codec
          .decodeAnimation(File('test/fixtures/$fixture').readAsBytesSync())
          .frames;
      // Churn allocations so a premature free would show up.
      for (var i = 0; i < 200; i++) {
        codec.decodeAnimation(File('test/fixtures/$fixture').readAsBytesSync());
      }
      expect(frames.first.rgba.length, frameBytes);
      expect(frames.first.rgba.any((b) => b != 0), isTrue);
    });

    test('rejects garbage', () {
      expect(
        () => codec.decodeAnimation(Uint8List.fromList(List.filled(64, 3))),
        throwsA(isA<ImageKitException>()),
      );
    });

    test('validates the animation it is given', () {
      expect(
        () => ImageAnimation(width: 2, height: 2, frames: []),
        throwsArgumentError,
      );
      expect(
        () => ImageAnimation(
          width: 2,
          height: 2,
          frames: [AnimationFrame(Uint8List(3), Duration.zero)],
        ),
        throwsArgumentError,
      );
    });
  });
}

void _expectFrame(
  Uint8List got,
  Uint8List want,
  bool exact,
  int maxColorError,
  String reason,
) {
  expect(got.length, want.length, reason: reason);
  if (exact) {
    expect(got, want, reason: reason);
    return;
  }
  for (var i = 0; i < got.length; i++) {
    if ((got[i] - want[i]).abs() > maxColorError) {
      fail('$reason: byte $i is ${got[i]}, want ${want[i]} ± $maxColorError');
    }
  }
}

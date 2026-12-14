import 'dart:typed_data';

/// One frame of an [ImageAnimation]: the full canvas as tightly packed RGBA
/// (already composited, so every frame can be shown on its own).
final class AnimationFrame {
  const AnimationFrame(this.rgba, this.duration);

  /// `width * height * 4` bytes.
  final Uint8List rgba;

  /// How long the frame is shown.
  final Duration duration;
}

/// A decoded animation (animated WebP, GIF, ...).
final class ImageAnimation {
  ImageAnimation({
    required this.width,
    required this.height,
    required this.frames,
    this.loopCount = 0,
  }) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Invalid canvas $width×$height');
    }
    if (frames.isEmpty) throw ArgumentError('An animation needs frames');
    for (final (i, f) in frames.indexed) {
      if (f.rgba.length < width * height * 4) {
        throw ArgumentError(
          'Frame $i has ${f.rgba.length} bytes, need ${width * height * 4}',
        );
      }
      if (f.duration.isNegative) {
        throw ArgumentError('Frame $i has a negative duration');
      }
    }
  }

  final int width;
  final int height;
  final List<AnimationFrame> frames;

  /// How many times to play; 0 means forever.
  final int loopCount;

  Duration get totalDuration =>
      frames.fold(Duration.zero, (sum, f) => sum + f.duration);
}

/// A codec that can read and write multi-frame images.
abstract interface class AnimatedCodec {
  /// Decodes every frame, composited onto the canvas. A still image decodes
  /// to a single frame.
  ImageAnimation decodeAnimation(Uint8List data);

  /// Encodes [animation]. [quality] is 0–100 where the format is lossy.
  Uint8List encodeAnimation(ImageAnimation animation, {int quality = 90});
}

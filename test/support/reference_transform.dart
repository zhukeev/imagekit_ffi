import 'dart:typed_data';

import 'package:imagekit_ffi/imagekit_ffi.dart' show TransformOp, XformOptions;

/// The plain Dart loop that `transformRgba` was until 0.2.0, kept as the
/// reference the native operations are compared with: one pixel at a time,
/// each landing where the transform sends it.
({Uint8List pixels, int width, int height}) referenceTransformRgba(
  Uint8List rgba,
  int width,
  int height, {
  TransformOp op = TransformOp.none,
  int options = XformOptions.none,
  int cropX = 0,
  int cropY = 0,
  int cropW = 0,
  int cropH = 0,
}) {
  var px = _asPixels(rgba, width * height);
  var w = width, h = height;

  if (options & XformOptions.crop != 0 && cropW > 0 && cropH > 0) {
    if (cropX < 0 ||
        cropY < 0 ||
        cropX + cropW > width ||
        cropY + cropH > height) {
      throw ArgumentError(
        'Crop $cropW×$cropH at ($cropX,$cropY) is outside $width×$height',
      );
    }
    final out = Uint32List(cropW * cropH);
    for (var y = 0; y < cropH; y++) {
      final s = (cropY + y) * w + cropX;
      out.setRange(y * cropW, (y + 1) * cropW, px, s);
    }
    px = out;
    w = cropW;
    h = cropH;
  }

  if (op != TransformOp.none) {
    final swap = switch (op) {
      TransformOp.transpose ||
      TransformOp.transverse ||
      TransformOp.rot90 ||
      TransformOp.rot270 => true,
      _ => false,
    };
    final nw = swap ? h : w, nh = swap ? w : h;
    final out = Uint32List(w * h);
    for (var y = 0; y < h; y++) {
      final row = y * w;
      for (var x = 0; x < w; x++) {
        final (dx, dy) = switch (op) {
          TransformOp.hflip => (w - 1 - x, y),
          TransformOp.vflip => (x, h - 1 - y),
          TransformOp.rot180 => (w - 1 - x, h - 1 - y),
          TransformOp.transpose => (y, x),
          TransformOp.rot90 => (h - 1 - y, x),
          TransformOp.rot270 => (y, w - 1 - x),
          TransformOp.transverse => (h - 1 - y, w - 1 - x),
          TransformOp.none => (x, y),
        };
        out[dy * nw + dx] = px[row + x];
      }
    }
    px = out;
    w = nw;
    h = nh;
  }

  final bytes = px.buffer.asUint8List(px.offsetInBytes, w * h * 4);
  if (options & XformOptions.gray != 0) {
    for (var i = 0; i < bytes.length; i += 4) {
      final y =
          (77 * bytes[i] + 150 * bytes[i + 1] + 29 * bytes[i + 2] + 128) >> 8;
      bytes[i] = bytes[i + 1] = bytes[i + 2] = y;
    }
  }
  return (pixels: bytes, width: w, height: h);
}

/// RGBA bytes viewed as one 32-bit value per pixel; copies only when the
/// bytes are not 4-byte aligned.
Uint32List _asPixels(Uint8List rgba, int count) {
  if (rgba.length < count * 4) {
    throw ArgumentError('Need ${count * 4} RGBA bytes, have ${rgba.length}');
  }
  if (rgba.offsetInBytes % 4 == 0) {
    // Copy: transforms must not modify the caller's buffer.
    return Uint32List.fromList(
      rgba.buffer.asUint32List(rgba.offsetInBytes, count),
    );
  }
  return Uint8List.fromList(
    rgba.sublist(0, count * 4),
  ).buffer.asUint32List(0, count);
}

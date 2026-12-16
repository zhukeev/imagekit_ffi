import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as cstr;

import '../ops/ops.dart';
import 'ffi_utils.dart';
import 'imagekit_core.dart';

/// Crop, rotate/flip and gray conversion on tightly packed RGBA pixels.
///
/// The work is done in native code. [rgba] is not modified; the result is a
/// new list.
///
/// With [XformOptions.crop] in [options] and a non-empty [cropW] × [cropH],
/// the rectangle at ([cropX], [cropY]) is cut out first and [op] is applied
/// to it. [XformOptions.gray] replaces red, green and blue by the BT.601
/// luma and keeps alpha.
///
/// Throws [ArgumentError] when the dimensions are not positive or are more
/// than 2^28 pixels, when [rgba] is shorter than `width * height * 4` bytes,
/// or when the crop rectangle is not inside the image.
({Uint8List pixels, int width, int height}) transformRgba(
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
  if (width <= 0 ||
      height <= 0 ||
      width > maxImagePixels ||
      height > maxImagePixels ||
      width * height > maxImagePixels) {
    throw ArgumentError('Invalid dimensions $width×$height');
  }
  if (rgba.length < width * height * 4) {
    throw ArgumentError(
      'Need ${width * height * 4} RGBA bytes, have ${rgba.length}',
    );
  }

  var x0 = 0, y0 = 0, w = width, h = height;
  if (options & XformOptions.crop != 0 && cropW > 0 && cropH > 0) {
    if (cropX < 0 ||
        cropY < 0 ||
        cropX + cropW > width ||
        cropY + cropH > height) {
      throw ArgumentError(
        'Crop $cropW×$cropH at ($cropX,$cropY) is outside $width×$height',
      );
    }
    x0 = cropX;
    y0 = cropY;
    w = cropW;
    h = cropH;
  }

  // The pixels to work on, copied into native memory row by row: this is
  // also the crop, and it leaves the caller's list alone.
  final len = w * h * 4;
  var buf = allocOutput(len);
  try {
    final view = buf.asTypedList(len);
    if (w == width) {
      view.setRange(0, len, rgba, y0 * width * 4);
    } else {
      for (var y = 0; y < h; y++) {
        view.setRange(
          y * w * 4,
          (y + 1) * w * 4,
          rgba,
          ((y0 + y) * width + x0) * 4,
        );
      }
    }

    final swapsSides = switch (op) {
      TransformOp.transpose ||
      TransformOp.transverse ||
      TransformOp.rot90 ||
      TransformOp.rot270 => true,
      _ => false,
    };
    if (swapsSides) {
      final out = allocOutput(len);
      final rc = opsTransform(buf, w, h, 0, 4, op.value, out, 0);
      checkOutputGuard(buf, len);
      cstr.malloc.free(buf);
      buf = out;
      _check(rc, 'transform');
      (w, h) = (h, w);
    } else if (op != TransformOp.none) {
      _check(opsTransformInPlace(buf, w, h, 0, 4, op.value), 'transform');
    }

    if (options & XformOptions.gray != 0) {
      _check(opsDesaturate(buf, w, h, 0, PixelFormat.rgba.value), 'gray');
    }

    final pixels = adoptOutput(buf, len);
    buf = ffi.nullptr;
    return (pixels: pixels, width: w, height: h);
  } finally {
    if (buf != ffi.nullptr) cstr.malloc.free(buf);
  }
}

void _check(int rc, String what) {
  // The arguments were validated above, so this is a bug, not bad input.
  if (rc != opsOk) throw StateError('Native $what failed with code $rc');
}

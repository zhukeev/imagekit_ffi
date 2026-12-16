import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as cstr;

import '../ops/ops.dart';
import 'ffi_utils.dart';
import 'imagekit_core.dart';
import 'native_codec.dart';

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

    final done = _turn(buf, w, h, op, options);
    buf = ffi.nullptr; // _turn took it over
    return (
      pixels: adoptOutput(done.pixels, done.width * done.height * 4),
      width: done.width,
      height: done.height,
    );
  } finally {
    if (buf != ffi.nullptr) cstr.malloc.free(buf);
  }
}

/// [transformRgba] for RGBA pixels that are already in native memory, as a
/// codec's `transform` has them between its decode and its encode.
///
/// Takes [picture] over: its buffer is returned, replaced by a new one or,
/// when this throws, freed.
NativePicture transformNativeRgba(
  NativePicture picture, {
  TransformOp op = TransformOp.none,
  int options = XformOptions.none,
  int cropX = 0,
  int cropY = 0,
  int cropW = 0,
  int cropH = 0,
}) {
  var (:pixels, :width, :height) = picture;
  try {
    if (options & XformOptions.crop != 0 && cropW > 0 && cropH > 0) {
      if (cropX < 0 ||
          cropY < 0 ||
          cropX + cropW > width ||
          cropY + cropH > height) {
        throw ArgumentError(
          'Crop $cropW×$cropH at ($cropX,$cropY) is outside $width×$height',
        );
      }
      final cut = allocOutput(cropW * cropH * 4);
      final rc = opsCrop(
        pixels,
        width,
        height,
        0,
        4,
        cropX,
        cropY,
        cropW,
        cropH,
        cut,
        0,
      );
      checkOutputGuard(pixels, width * height * 4);
      cstr.malloc.free(pixels);
      pixels = cut;
      (width, height) = (cropW, cropH);
      _check(rc, 'crop');
    }
    final buf = pixels;
    pixels = ffi.nullptr; // _turn takes it over
    return _turn(buf, width, height, op, options);
  } finally {
    if (pixels != ffi.nullptr) cstr.malloc.free(pixels);
  }
}

/// Applies [op], then [XformOptions.gray] if set in [options], to the
/// [w] × [h] RGBA pixels at [buf]. Takes [buf] over, as
/// [transformNativeRgba] does.
NativePicture _turn(
  ffi.Pointer<ffi.Uint8> buf,
  int w,
  int h,
  TransformOp op,
  int options,
) {
  final len = w * h * 4;
  try {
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

    final result = (pixels: buf, width: w, height: h);
    buf = ffi.nullptr;
    return result;
  } finally {
    if (buf != ffi.nullptr) cstr.malloc.free(buf);
  }
}

void _check(int rc, String what) {
  // The arguments were validated above, so this is a bug, not bad input.
  if (rc != opsOk) throw StateError('Native $what failed with code $rc');
}

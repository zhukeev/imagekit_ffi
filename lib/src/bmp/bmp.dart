// bmp_codec.dart
import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as cstr;
import 'package:imagekit_ffi/src/core/ffi_utils.dart';
import 'package:imagekit_ffi/src/core/imagekit_core.dart';

part 'bindings.dart';

/// BMP-specific exception.
class BmpException extends ImageKitException {
  const BmpException(super.code, super.message);
}

/// Stateless BMP codec implementing [ImageCodec].
///
/// - Поддерживает 24-bit (BGR) и 32-bit (BGRA) BMP.
/// - В декоде возвращает tightly-packed буфер.
/// - В encode игнорирует [quality]/[subsampling], использует [flags] для bottomUp.
final class BmpCodec extends ImageCodec with FfiHelpers {
  @override
  int get errCap => 256;

  @override
  String versionString() {
    final buf = allocBuf();
    try {
      final rc = _bmpx_version_str(buf.cast<ffi.Uint8>(), errCap);
      if (rc != 0) return 'unknown';
      return readCString(buf);
    } finally {
      freeAll([buf]);
    }
  }

  @override
  Header getHeader(Uint8List data) {
    final ptr = copyToNative(data);
    final w = cstr.calloc<ffi.Int32>();
    final h = cstr.calloc<ffi.Int32>();
    final cs = cstr.calloc<ffi.Int32>();
    final err = allocBuf();

    try {
      final rc = _bmpx_get_header(
        ptr.cast<ffi.Uint8>(),
        data.length,
        w,
        h,
        cs,
        err,
        errCap,
      );
      if (rc != 0) {
        throw BmpException(rc, readCString(err));
      }
      final width = w.value;
      final height = h.value;
      if (width <= 0 || height <= 0) {
        throw BmpException(-100, 'Invalid BMP dimensions: $width×$height');
      }
      return Header(
        width: width,
        height: height,
        subsampling: Subsampling.s444, // для BMP всегда full chroma
        colorspace: cs.value,
      );
    } finally {
      freeAll([ptr, w, h, cs, err]);
    }
  }

  @override
  Uint8List decode(
    Uint8List data, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    int flags = Flags.none,
  }) {
    final header = getHeader(data);
    final outBpp = pixelFormat.bytesPerPixel;
    final outLen = header.width * header.height * outBpp;

    final inPtr = copyToNative(data);
    final outPtr = cstr.calloc<ffi.Uint8>(outLen);
    final err = allocBuf();

    try {
      final rc = _bmpx_decode_to_pixels(
        inPtr.cast<ffi.Uint8>(),
        data.length,
        outPtr,
        0, // tight stride
        header.width,
        header.height,
        pixelFormat.value,
        flags,
        err,
        errCap,
      );
      if (rc != 0) {
        throw BmpException(rc, readCString(err));
      }
      return Uint8List.fromList(outPtr.asTypedList(outLen));
    } finally {
      freeAll([inPtr, outPtr, err]);
    }
  }

  @override
  Uint8List encode(
    Uint8List pixels,
    int width,
    int height, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    Subsampling subsampling = Subsampling.s444, // ignored
    int quality = 90, // ignored
    int flags = Flags.none,
    int? pitchBytes,
  }) {
    final bpp = pixelFormat.bytesPerPixel;
    final pitch = pitchBytes ?? width * bpp;
    final required = pitch * height;

    if (pixels.length < required) {
      throw ArgumentError(
        'Pixel buffer too small: have=${pixels.length}, need=$required '
        'for $width×$height, pitch=$pitch, bpp=$bpp',
      );
    }
    if (pixelFormat == PixelFormat.cmyk) {
      throw const BmpException(-200, 'CMYK is not supported for BMP encode');
    }

    final inPtr = copyToNative(pixels, len: required);
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();

    try {
      final rc = _bmpx_encode_from_pixels(
        inPtr.cast<ffi.Uint8>(),
        width,
        height,
        pitch,
        pixelFormat.value,
        flags,
        outPtr,
        outLen,
        err,
        errCap,
      );
      if (rc != 0) {
        throw BmpException(rc, readCString(err));
      }

      final nativeBuf = outPtr.value;
      if (nativeBuf == ffi.nullptr) {
        throw const BmpException(-999, 'Native BMP encoder returned null buffer');
      }
      final bytes = nativeBuf.cast<ffi.Uint8>().asTypedList(outLen.value);
      final copy = Uint8List.fromList(bytes);
      _bmpx_free(nativeBuf);
      return copy;
    } finally {
      freeAll([inPtr, outPtr, outLen, err]);
    }
  }

  @override
  Uint8List transform(
    Uint8List data, {
    TransformOp op = TransformOp.none,
    int options = XformOptions.none,
    int cropX = 0,
    int cropY = 0,
    int cropW = 0,
    int cropH = 0,
    int flags = Flags.none,
  }) {
    // Для BMP делаем transform в RGBA:
    // decode → (crop) → (rotate/flip) → (optional gray) → encode.
    final header = getHeader(data);

    // Если трансформов нет и crop не задан, просто возвращаем копию.
    final hasCrop = (options & XformOptions.crop) != 0 &&
        cropW > 0 &&
        cropH > 0;
    final hasOp = op != TransformOp.none;
    final gray = (options & XformOptions.gray) != 0;

    if (!hasCrop && !hasOp && !gray) {
      // Просто скопировать (на всякий случай, чтобы не шарить тот же буфер).
      return Uint8List.fromList(data);
    }

    // 1) Decode → RGBA
    final rgba = decode(data, pixelFormat: PixelFormat.rgba, flags: flags);
    var w = header.width;
    var h = header.height;

    Uint8List current = rgba;

    // 2) Crop (если надо)
    if (hasCrop) {
      final cx = cropX.clamp(0, w);
      final cy = cropY.clamp(0, h);
      final cw = cropW.clamp(0, w - cx);
      final ch = cropH.clamp(0, h - cy);
      if (cw <= 0 || ch <= 0) {
        throw const BmpException(-300, 'Invalid crop rectangle');
      }
      current = _cropRgba(current, w, h, cx, cy, cw, ch);
      w = cw;
      h = ch;
    }

    // 3) Transform-op
    if (hasOp) {
      final result = _transformOpRgba(current, w, h, op);
      current = result.pixels;
      w = result.width;
      h = result.height;
    }

    // 4) Gray (если надо)
    if (gray) {
      _makeGrayInPlace(current);
    }

    // 5) Encode обратно в BMP (RGBA → BMP)
    return encode(
      current,
      w,
      h,
      pixelFormat: PixelFormat.rgba,
      subsampling: Subsampling.s444,
      quality: 90,
      flags: flags,
    );
  }

  /* ====================== RGBA helpers ====================== */

  Uint8List _cropRgba(
    Uint8List src,
    int width,
    int height,
    int x,
    int y,
    int cw,
    int ch,
  ) {
    final out = Uint8List(cw * ch * 4);
    final srcRowStride = width * 4;
    final dstRowStride = cw * 4;

    for (var row = 0; row < ch; row++) {
      final srcOffset = ((y + row) * width + x) * 4;
      final dstOffset = row * dstRowStride;
      out.setRange(
        dstOffset,
        dstOffset + dstRowStride,
        src,
        srcOffset,
      );
    }
    return out;
  }

  ({Uint8List pixels, int width, int height}) _transformOpRgba(
    Uint8List src,
    int width,
    int height,
    TransformOp op,
  ) {
    switch (op) {
      case TransformOp.none:
        return (pixels: Uint8List.fromList(src), width: width, height: height);
      case TransformOp.hflip:
        return _flipHorizontal(src, width, height);
      case TransformOp.vflip:
        return _flipVertical(src, width, height);
      case TransformOp.rot90:
        return _rotate90(src, width, height);
      case TransformOp.rot180:
        return _rotate180(src, width, height);
      case TransformOp.rot270:
        return _rotate270(src, width, height);
      case TransformOp.transpose:
        return _transpose(src, width, height);
      case TransformOp.transverse:
        return _transverse(src, width, height);
    }
  }

  ({Uint8List pixels, int width, int height}) _flipHorizontal(
    Uint8List src,
    int width,
    int height,
  ) {
    final out = Uint8List(src.length);
    final rowStride = width * 4;

    for (var y = 0; y < height; y++) {
      final srcRow = y * rowStride;
      final dstRow = y * rowStride;
      for (var x = 0; x < width; x++) {
        final srcIdx = srcRow + x * 4;
        final dstIdx = dstRow + (width - 1 - x) * 4;
        out[dstIdx + 0] = src[srcIdx + 0];
        out[dstIdx + 1] = src[srcIdx + 1];
        out[dstIdx + 2] = src[srcIdx + 2];
        out[dstIdx + 3] = src[srcIdx + 3];
      }
    }
    return (pixels: out, width: width, height: height);
  }

  ({Uint8List pixels, int width, int height}) _flipVertical(
    Uint8List src,
    int width,
    int height,
  ) {
    final out = Uint8List(src.length);
    final rowStride = width * 4;

    for (var y = 0; y < height; y++) {
      final srcRow = y * rowStride;
      final dstRow = (height - 1 - y) * rowStride;
      out.setRange(dstRow, dstRow + rowStride, src, srcRow);
    }
    return (pixels: out, width: width, height: height);
  }

  ({Uint8List pixels, int width, int height}) _rotate90(
    Uint8List src,
    int width,
    int height,
  ) {
    final newW = height;
    final newH = width;
    final out = Uint8List(src.length);

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final srcIdx = (y * width + x) * 4;
        final nx = height - 1 - y;
        final ny = x;
        final dstIdx = (ny * newW + nx) * 4;
        out[dstIdx + 0] = src[srcIdx + 0];
        out[dstIdx + 1] = src[srcIdx + 1];
        out[dstIdx + 2] = src[srcIdx + 2];
        out[dstIdx + 3] = src[srcIdx + 3];
      }
    }
    return (pixels: out, width: newW, height: newH);
  }

  ({Uint8List pixels, int width, int height}) _rotate180(
    Uint8List src,
    int width,
    int height,
  ) {
    final out = Uint8List(src.length);

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final srcIdx = (y * width + x) * 4;
        final nx = width - 1 - x;
        final ny = height - 1 - y;
        final dstIdx = (ny * width + nx) * 4;
        out[dstIdx + 0] = src[srcIdx + 0];
        out[dstIdx + 1] = src[srcIdx + 1];
        out[dstIdx + 2] = src[srcIdx + 2];
        out[dstIdx + 3] = src[srcIdx + 3];
      }
    }
    return (pixels: out, width: width, height: height);
  }

  ({Uint8List pixels, int width, int height}) _rotate270(
    Uint8List src,
    int width,
    int height,
  ) {
    final newW = height;
    final newH = width;
    final out = Uint8List(src.length);

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final srcIdx = (y * width + x) * 4;
        final nx = y;
        final ny = width - 1 - x;
        final dstIdx = (ny * newW + nx) * 4;
        out[dstIdx + 0] = src[srcIdx + 0];
        out[dstIdx + 1] = src[srcIdx + 1];
        out[dstIdx + 2] = src[srcIdx + 2];
        out[dstIdx + 3] = src[srcIdx + 3];
      }
    }
    return (pixels: out, width: newW, height: newH);
  }

  ({Uint8List pixels, int width, int height}) _transpose(
    Uint8List src,
    int width,
    int height,
  ) {
    final newW = height;
    final newH = width;
    final out = Uint8List(src.length);

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final srcIdx = (y * width + x) * 4;
        final nx = y;
        final ny = x;
        final dstIdx = (ny * newW + nx) * 4;
        out[dstIdx + 0] = src[srcIdx + 0];
        out[dstIdx + 1] = src[srcIdx + 1];
        out[dstIdx + 2] = src[srcIdx + 2];
        out[dstIdx + 3] = src[srcIdx + 3];
      }
    }
    return (pixels: out, width: newW, height: newH);
  }

  ({Uint8List pixels, int width, int height}) _transverse(
    Uint8List src,
    int width,
    int height,
  ) {
    final newW = height;
    final newH = width;
    final out = Uint8List(src.length);

    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final srcIdx = (y * width + x) * 4;
        final nx = height - 1 - y;
        final ny = width - 1 - x;
        final dstIdx = (ny * newW + nx) * 4;
        out[dstIdx + 0] = src[srcIdx + 0];
        out[dstIdx + 1] = src[srcIdx + 1];
        out[dstIdx + 2] = src[srcIdx + 2];
        out[dstIdx + 3] = src[srcIdx + 3];
      }
    }
    return (pixels: out, width: newW, height: newH);
  }

  void _makeGrayInPlace(Uint8List rgba) {
    final len = rgba.length ~/ 4;
    for (var i = 0; i < len; i++) {
      final idx = i * 4;
      final r = rgba[idx + 0];
      final g = rgba[idx + 1];
      final b = rgba[idx + 2];
      final y = ((77 * r + 150 * g + 29 * b + 128) >> 8) & 0xFF;
      rgba[idx + 0] = y;
      rgba[idx + 1] = y;
      rgba[idx + 2] = y;
      // alpha оставляем
    }
  }
}
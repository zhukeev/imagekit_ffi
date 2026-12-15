// High-level Dart wrapper around the WebP C glue (see `part 'bindings.dart';`).
// Only uses symbols exported as `ik_webp_*`.
//
// Exposed API (parity with other codecs):
//   - class WebpKit implements ImageCodec with:
//       * versionString() -> String
//       * getHeader(bytes) -> Header(width,height,subsampling,colorspace)
//       * decode(bytes, pixelFormat, flags) -> Uint8List (tight buffer)
//       * encode(pixels, w, h, pixelFormat, subsampling, quality, flags, pitchBytes)
//       * transform(webpBytes, op, options, cropX/Y/W/H, flags) -> Uint8List
//
// Notes:
//   - Lossy WebP only supports chroma subsampling 4:2:0. We coerce s422 to s420.
//   - 4:4:4 (no subsampling) means lossless.
//   - `flags` currently unused but kept for API symmetry.
//   - Returned buffers are copied into Dart and freed via `ik_webp_free()`.
//
// Errors throw `ImageKitException(code, message)`.

import 'dart:ffi' as ffi;
import 'dart:typed_data';
import 'package:ffi/ffi.dart' as cstr;
import 'package:imagekit_ffi/src/core/animation.dart';
import 'package:imagekit_ffi/src/core/animation_ffi.dart';
import 'package:imagekit_ffi/src/core/ffi_utils.dart';
import 'package:imagekit_ffi/src/core/imagekit_core.dart';

part 'bindings.dart';

final class WebpKit extends ImageCodec
    with FfiHelpers, AnimationFfi
    implements AnimatedCodec {
  /// Decodes an animated WebP (a still WebP gives one frame). Frames are
  /// composited onto the canvas.
  @override
  ImageAnimation decodeAnimation(Uint8List data) => decodeAnimationWith(
    data,
    (d, len, frames, durs, count, w, h, loop, err) => _ik_webp_anim_decode(
      d,
      len,
      frames,
      durs,
      count,
      w,
      h,
      loop,
      err,
      errCap,
    ),
    free: _ikWebpFreeFinalizer,
    freeNow: _ik_webp_free,
    error: WebpException.new,
  );

  /// Encodes an animated WebP. [quality] 0–100 for lossy frames; with
  /// [lossless] every frame is lossless and [quality] is ignored.
  @override
  Uint8List encodeAnimation(
    ImageAnimation animation, {
    int quality = 90,
    bool lossless = false,
  }) {
    if (quality < 0 || quality > 100) {
      throw RangeError.range(quality, 0, 100, 'quality');
    }
    return encodeAnimationWith(
      animation,
      (frames, durs, out, outLen, err) => _ik_webp_anim_encode(
        frames,
        animation.width,
        animation.height,
        animation.frames.length,
        durs,
        animation.loopCount,
        quality,
        lossless ? 1 : 0,
        out,
        outLen,
        err,
        errCap,
      ),
      free: _ikWebpFreeFinalizer,
      error: WebpException.new,
    );
  }

  @override
  int get errCap => 256;

  @override
  String versionString() {
    final buf = allocBuf();
    try {
      final rc = _ik_webp_version_str(buf, errCap);
      if (rc != 0) return 'unknown';
      return readCString(buf);
    } finally {
      freeAll([buf]);
    }
  }

  @override
  Header getHeader(Uint8List bytes) {
    final p = copyToNative(bytes);
    try {
      return _header(p, bytes.length);
    } finally {
      freeAll([p]);
    }
  }

  /// Header of a WebP already in native memory (no extra copy).
  Header _header(ffi.Pointer<ffi.Uint8> p, int len) {
    final w = cstr.calloc<ffi.Int32>(), h = cstr.calloc<ffi.Int32>();
    final err = allocBuf();
    try {
      final rc = _ik_webp_get_info(p, len, w, h, err, errCap);
      if (rc != 0) throw ImageKitException(rc, readCString(err));
      // subsampling/colorspace are not exposed by WebP header API;
      // we keep placeholders for API parity.
      return Header(
        width: w.value,
        height: h.value,
        subsampling: Subsampling.s422, // best guess for lossy
        colorspace: 0,
      );
    } finally {
      freeAll([w, h, err]);
    }
  }

  @override
  Uint8List decode(
    Uint8List bytes, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    int flags = 0,
  }) {
    final inp = copyToNative(bytes);
    final Header hdr;
    try {
      hdr = _header(inp, bytes.length);
    } catch (_) {
      freeAll([inp]);
      rethrow;
    }
    final outLen = hdr.width * hdr.height * pixelFormat.bytesPerPixel;
    var out = allocOut(outLen);
    final err = allocBuf();

    try {
      final rc = _ik_webp_decode_to_pixels(
        inp,
        bytes.length,
        out,
        0, // tight pitch
        hdr.width,
        hdr.height,
        pixelFormat.value,
        err,
        errCap,
      );
      if (rc != 0) throw ImageKitException(rc, readCString(err));
      final result = adoptMalloced(out, outLen);
      out = ffi.nullptr; // now owned by `result`
      return result;
    } finally {
      freeAll([inp, out, err]);
    }
  }

  /// Encodes pixels to WebP.
  ///
  /// [subsampling] picks the mode. [Subsampling.s444] is lossless: decoding
  /// gives back exactly the pixels that went in, alpha and the colour under
  /// transparent pixels included, and [quality] is ignored. Anything else is
  /// lossy 4:2:0 at [quality] 0–100.
  @override
  Uint8List encode(
    Uint8List pixels,
    int width,
    int height, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    Subsampling subsampling = Subsampling.y420,
    int quality = 90, // 0..100
    int flags = 0,
    int? pitchBytes,
  }) {
    if (quality < 0 || quality > 100) {
      throw ArgumentError.value(quality, 'quality', 'Expected 0..100');
    }

    // lossy WebP supports only 4:2:0 — coerce s422 -> s420.
    if (subsampling == Subsampling.s422) {
      subsampling = Subsampling.y420;
    }

    final pitch = checkEncodeArgs(
      pixels,
      width,
      height,
      pixelFormat,
      pitchBytes,
    );

    final inPtr = copyToNative(pixels, len: pitch * height);
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();

    try {
      final rc = _ik_webp_encode_from_pixels_ex(
        inPtr,
        width,
        pitch,
        height,
        pixelFormat.value,
        subsampling.value, // s444 => lossless in the C glue
        quality,
        outPtr,
        outLen,
        err,
        errCap,
      );
      if (rc != 0) throw ImageKitException(rc, readCString(err));

      final nativeBuf = outPtr.value;
      if (nativeBuf == ffi.nullptr) {
        throw ImageKitException(-999, 'Native encoder returned null buffer');
      }
      return adoptNative(nativeBuf, outLen.value, _ikWebpFreeFinalizer);
    } finally {
      freeAll([inPtr, outPtr, outLen, err]);
    }
  }

  @override
  Uint8List transform(
    Uint8List webpBytes, {
    TransformOp op = TransformOp.none,
    int options = XformOptions.none,
    int cropX = 0,
    int cropY = 0,
    int cropW = 0,
    int cropH = 0,
    int flags = 0,
  }) {
    final inPtr = copyToNative(webpBytes);
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();

    try {
      final rc = _ik_webp_transform_simple(
        inPtr,
        webpBytes.length,
        op.value,
        options,
        cropX,
        cropY,
        cropW,
        cropH,
        outPtr,
        outLen,
        flags,
        err,
        errCap,
      );
      if (rc != 0) throw ImageKitException(rc, readCString(err));

      final nativeBuf = outPtr.value;
      if (nativeBuf == ffi.nullptr) {
        throw ImageKitException(-999, 'Transform returned null buffer');
      }
      return adoptNative(nativeBuf, outLen.value, _ikWebpFreeFinalizer);
    } finally {
      freeAll([inPtr, outPtr, outLen, err]);
    }
  }
}

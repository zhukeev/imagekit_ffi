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
//   - Lossy WebP is always 4:2:0, whatever `subsampling` says.
//   - 4:4:4 (no subsampling) means lossless, unless `WebpKit.lossless` is set.
//   - `flags` currently unused but kept for API symmetry.
//   - Returned buffers are copies; the native memory is freed at once.
//
// Errors throw `ImageKitException(code, message)`.

import 'dart:ffi' as ffi;
import 'dart:typed_data';
import 'package:ffi/ffi.dart' as cstr;
import 'package:imagekit_ffi/src/core/animation.dart';
import 'package:imagekit_ffi/src/core/animation_ffi.dart';
import 'package:imagekit_ffi/src/core/ffi_utils.dart';
import 'package:imagekit_ffi/src/core/imagekit_core.dart';
import 'package:imagekit_ffi/src/core/native_codec.dart';
import 'package:meta/meta.dart';

part 'bindings.dart';

/// WebP codec (libwebp): lossy and lossless stills, and animation.
///
/// The constructor takes the encoder settings that `quality` does not
/// cover. They apply to [encode], [encodeAnimation] and the re-encode in
/// [transform]; decoding has none.
final class WebpKit extends ImageCodec
    with FfiHelpers, AnimationFfi
    implements AnimatedCodec, NativeCodec {
  /// The glue's `IK_WEBP_LOSSLESS_BY_SUBSAMPLING`.
  static const int _losslessBySubsampling = -1;

  /// Encoder effort, 0 (fastest) to 6 (slowest, smallest file). Default 4,
  /// libwebp's own. For lossy and for lossless encoding.
  ///
  /// On photographs, 2 takes half the time of 4 and gives files about 7 %
  /// larger at the same quality; 0 takes a third of the time for about 20 %.
  /// 6 takes twice the time for 1–3 % less.
  final int method;

  /// Lossy only. Converts RGB to YUV 4:2:0 with libwebp's sharp filter in
  /// place of plain averaging: thin coloured lines and the edges between
  /// saturated colours keep their colour. Slower, and the file is a little
  /// larger. Default off, as in libwebp.
  final bool sharpYuv;

  /// Lossless only. 100 (default) keeps every pixel. Lower values let the
  /// encoder change pixel values slightly where that makes them compress
  /// better: by up to 1 from 80, 2 from 60, 4 from 40, 8 from 20 and 16
  /// below that. The file is smaller and no longer exact, and the colour
  /// under fully transparent pixels is not kept. Not used for animation.
  ///
  /// Meant for photographs, where 60 gives about 63 % of the exact size. On
  /// flat graphics the file can come out larger than the exact one.
  final int nearLossless;

  /// Whether [encode] writes a lossless file. Left as `null` it follows the
  /// `subsampling` passed to [encode]: [Subsampling.s444] is lossless,
  /// anything else is lossy. [encodeAnimation] has its own `lossless`
  /// argument and [transform] keeps the mode of its source.
  final bool? lossless;

  /// Throws [RangeError] unless [method] is 0..6 and [nearLossless] 0..100.
  WebpKit({
    this.method = 4,
    this.sharpYuv = false,
    this.nearLossless = 100,
    this.lossless,
  }) {
    RangeError.checkValueInInterval(method, 0, 6, 'method');
    RangeError.checkValueInInterval(nearLossless, 0, 100, 'nearLossless');
  }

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
  /// [lossless] every frame is lossless and [quality] is ignored. [method]
  /// and, for lossy frames, [sharpYuv] apply as they do to [encode].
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
        method,
        sharpYuv ? 1 : 0,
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
    try {
      final picture = decodeNative(inp, bytes.length, pixelFormat: pixelFormat);
      return adoptMalloced(
        picture.pixels,
        picture.width * picture.height * pixelFormat.bytesPerPixel,
      );
    } finally {
      freeAll([inp]);
    }
  }

  @override
  @internal
  NativePicture decodeNative(
    ffi.Pointer<ffi.Uint8> data,
    int length, {
    required PixelFormat pixelFormat,
    int? flags,
    int minWidth = 0,
    int minHeight = 0,
  }) {
    final hdr = _header(data, length);
    final out = allocOut(hdr.width * hdr.height * pixelFormat.bytesPerPixel);
    final err = allocBuf();
    try {
      final rc = _ik_webp_decode_to_pixels(
        data,
        length,
        out,
        0, // tight pitch
        hdr.width,
        hdr.height,
        pixelFormat.value,
        err,
        errCap,
      );
      if (rc != 0) throw ImageKitException(rc, readCString(err));
      return (pixels: out, width: hdr.width, height: hdr.height);
    } catch (_) {
      freeAll([out]);
      rethrow;
    } finally {
      freeAll([err]);
    }
  }

  /// Encodes pixels to WebP.
  ///
  /// [subsampling] picks the mode unless [lossless] is set.
  /// [Subsampling.s444] is lossless: decoding gives back exactly the pixels
  /// that went in, alpha and the colour under transparent pixels included,
  /// and [quality] is ignored. Anything else is lossy 4:2:0 at [quality]
  /// 0–100. [method], [sharpYuv] and [nearLossless] apply as described on
  /// them.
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

    final pitch = checkEncodeArgs(
      pixels,
      width,
      height,
      pixelFormat,
      pitchBytes,
    );

    final inPtr = copyToNative(pixels, len: pitch * height);
    try {
      return encodeNative(
        inPtr,
        width,
        height,
        pixelFormat: pixelFormat,
        pitchBytes: pitch,
        subsampling: subsampling,
        quality: quality,
      );
    } finally {
      freeAll([inPtr]);
    }
  }

  @override
  @internal
  Uint8List encodeNative(
    ffi.Pointer<ffi.Uint8> pixels,
    int width,
    int height, {
    required PixelFormat pixelFormat,
    required int pitchBytes,
    Subsampling? subsampling,
    int? quality,
    int? flags,
  }) {
    quality ??= 90;
    if (quality < 0 || quality > 100) {
      throw ArgumentError.value(quality, 'quality', 'Expected 0..100');
    }
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();

    try {
      final rc = _ik_webp_encode_from_pixels_ex(
        pixels,
        width,
        pitchBytes,
        height,
        pixelFormat.value,
        (subsampling ?? Subsampling.y420).value,
        quality,
        switch (lossless) {
          null => _losslessBySubsampling,
          true => 1,
          false => 0,
        },
        method,
        sharpYuv ? 1 : 0,
        nearLossless,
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
      freeAll([outPtr, outLen, err]);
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
        method,
        sharpYuv ? 1 : 0,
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

// High-level Dart wrapper around the PNG C glue (see `part 'bindings.dart';`).
// Only uses symbols exported as `ik_png_*`.
//
// What’s exposed (API parity with TurboJpeg):
//   - class PngKit implements ImageCodec with:
//       * versionString() -> String
//       * getHeader(pngBytes) -> Header(width,height,subsampling,colorspace)
//       * decode(pngBytes, pixelFormat, flags) -> Uint8List (tight buffer)
//       * encode(pixels, w, h, pixelFormat, subsampling, quality, flags, pitchBytes)
//       * transform(pngBytes, op, options, cropX/Y/W/H, flags) -> Uint8List
//
// Notes specific to PNG:
//   - `subsampling` is ignored (PNG is lossless RGB(A)/Gray). We keep the param for API parity.
//   - `quality` is ignored (PNG is lossless). Use `compressionLevel` and `filters`.
//   - `flags` are currently a no-op for PNG but kept for symmetry with JPEG.
//   - All C `char*` error buffers are passed/owned by Dart; we read them as UTF-8.
//   - Returned PNG buffers are copied into Dart and freed via `ik_png_free()`.
//
// Supported PixelFormat here: rgb, bgr, rgbx, bgrx, xbgr, xrgb, gray, rgba, bgra, abgr, argb.
// CMYK is not supported and will yield an error from the native glue.
//
// Errors throw `PngException(code, message)`.
//
// Thread-safety:
//   - The wrapper is stateless; calls allocate temporary buffers per request.
//   - Safe to call concurrently from multiple isolates as long as the underlying libpng is
//     linked/used in a thread-safe manner (our glue uses per-call state).

// ignore_for_file: non_constant_identifier_names

import 'dart:ffi' as ffi;
import 'dart:typed_data';
import 'package:ffi/ffi.dart' as cstr;
import 'package:imagekit_ffi/src/core/ffi_utils.dart';
import 'package:imagekit_ffi/src/core/imagekit_core.dart';

part 'bindings.dart';

/// Static, stateless PNG codec.
///
/// Responsibilities:
/// - Report libpng version via [versionString].
/// - Read width/height from the PNG header via [getHeader].
/// - Decode PNG bytes to a tightly-packed pixel buffer via [decode].
/// - Encode a pixel buffer to PNG bytes via [encode].
/// - Apply simple pixel-domain transforms (rotate/flip/crop) via [transform].
/// Row filters for [PngKit.encode]. Same bit values as libpng's
/// `PNG_FILTER_*`; combine with `|` to let libpng pick per row.
abstract final class PngFilters {
  static const int none = 0x08;
  static const int sub = 0x10;
  static const int up = 0x20;
  static const int avg = 0x40;
  static const int paeth = 0x80;

  /// All filters, chosen adaptively per row (libpng's `PNG_ALL_FILTERS`).
  /// Smallest output; the usual choice.
  static const int adaptive = none | sub | up | avg | paeth;
}

final class PngKit extends ImageCodec with FfiHelpers {
  /// Size (bytes) of temporary native error buffers (includes trailing NUL).
  /// Increase if you see truncated messages.
  @override
  int get errCap => 256;

  /// Returns the human-readable libpng version (e.g. `"1.6.59"`), or `"unknown"` if the call fails.
  @override
  String versionString() {
    final buf = allocBuf();
    try {
      final rc = _ik_png_version_str(buf, errCap);
      if (rc != 0) return 'unknown';
      return readCString(buf);
    } finally {
      freeAll([buf]);
    }
  }

  /// Parses the PNG header and returns basic metadata.
  ///
  /// This does **not** decode pixel data. For PNG we return:
  /// - [Header.width], [Header.height] from IHDR
  /// - [Header.subsampling] forced to `Subsampling.s444` (API parity)
  /// - [Header.colorspace] set to `0` (placeholder)
  @override
  Header getHeader(Uint8List pngBytes) {
    final png = copyToNative(pngBytes);
    try {
      return _header(png, pngBytes.length);
    } finally {
      freeAll([png]);
    }
  }

  /// Header of a PNG already in native memory (no extra copy).
  Header _header(ffi.Pointer<ffi.Uint8> png, int len) {
    final w = cstr.calloc<ffi.Int32>(), h = cstr.calloc<ffi.Int32>();
    final err = allocBuf();
    try {
      final rc = _ik_png_get_info(png, len, w, h, err, errCap);
      if (rc != 0) throw PngException(rc, readCString(err));
      return Header(
        width: w.value,
        height: h.value,
        subsampling: Subsampling.s444, // PNG has no chroma subsampling
        colorspace: 0,
      );
    } finally {
      freeAll([w, h, err]);
    }
  }

  /// Decodes a PNG into a tightly-packed buffer in the requested [pixelFormat].
  ///
  /// The result length is `width * height * pixelFormat.bytesPerPixel`.
  /// [flags] is currently ignored (kept for interface parity with JPEG).
  ///
  /// Formats without alpha keep each pixel's colour and drop its alpha, as
  /// in the other codecs: a transparent PNG is not flattened onto a
  /// background. [PixelFormat.gray] is the BT.601 luma of the colour.
  ///
  /// The result is 8 bits per channel in sRGB. A file with a gAMA chunk is
  /// converted; a 16-bit file that has neither gAMA nor sRGB is taken as
  /// sRGB already.
  @override
  Uint8List decode(
    Uint8List pngBytes, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    int flags = Flags.none, // kept for symmetry, ignored
  }) {
    final png = copyToNative(pngBytes);
    final Header header;
    try {
      header = _header(png, pngBytes.length);
    } catch (_) {
      freeAll([png]);
      rethrow;
    }
    final outLen = header.width * header.height * pixelFormat.bytesPerPixel;
    var out = allocOut(outLen);
    final err = allocBuf();

    try {
      final rc = _ik_png_decode_to_pixels(
        png,
        pngBytes.length,
        out,
        0, // tight pitch
        header.width,
        header.height,
        pixelFormat.value,
        err,
        errCap,
      );
      if (rc != 0) throw PngException(rc, readCString(err));
      final result = adoptMalloced(out, outLen);
      out = ffi.nullptr; // now owned by `result`
      return result;
    } finally {
      freeAll([png, out, err]);
    }
  }

  /// Encodes a raw pixel buffer to PNG bytes.
  ///
  /// Parameters:
  /// - [pixelFormat]: one of the supported formats (e.g. RGBA, RGB).
  /// - [subsampling]: ignored (PNG does not subsample chroma).
  /// - [quality]: ignored (PNG is lossless).
  /// - [compressionLevel]: zlib level 0..9. 6 (default) is zlib's usual
  ///   balance; 1–3 encode several times faster for files about 10–20 %
  ///   larger; 9 is very slow for a few percent smaller output.
  /// - [filters]: a [PngFilters] mask; defaults to [PngFilters.adaptive].
  /// - [pitchBytes]: row stride in bytes; defaults to `width * bpp`.
  /// - [flags]: reserved for future use.
  ///
  /// Throws [ArgumentError] if the size is not positive or more than 2^28
  /// pixels, if [pitchBytes] is shorter than a row, or if [pixels] has fewer
  /// than `pitchBytes * height` bytes.
  @override
  Uint8List encode(
    Uint8List pixels,
    int width,
    int height, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    // keep parity with JPEG, even if PNG ignores some:
    Subsampling subsampling = Subsampling.s444, // NO-OP for PNG
    int quality = 90, // NO-OP for PNG (lossless)
    int flags = Flags.none,
    int? pitchBytes,
    int compressionLevel = 6,
    int filters = PngFilters.adaptive,
  }) {
    if (compressionLevel < 0 || compressionLevel > 9) {
      throw RangeError.range(compressionLevel, 0, 9, 'compressionLevel');
    }
    if (filters & ~PngFilters.adaptive != 0 || filters == 0) {
      throw ArgumentError.value(filters, 'filters', 'Use PngFilters bits');
    }
    const int interlaceNone = 0; // non-interlaced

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
      final rc = _ik_png_encode_from_pixels_ex(
        inPtr,
        width,
        pitch,
        height,
        pixelFormat.value,
        compressionLevel,
        filters,
        interlaceNone,
        outPtr,
        outLen,
        err,
        errCap,
      );
      if (rc != 0) throw PngException(rc, readCString(err));

      final nativeBuf = outPtr.value;
      if (nativeBuf == ffi.nullptr) {
        throw PngException(-999, 'Native encoder returned null buffer');
      }
      return adoptNative(nativeBuf, outLen.value, _ikPngFreeFinalizer);
    } finally {
      freeAll([inPtr, outPtr, outLen, err]);
    }
  }

  /// Applies simple pixel-domain transforms to a PNG and returns a new PNG.
  ///
  /// Supported operations: rotate, flip (H/V), transpose, transverse, crop.
  /// [options] accepts the same bitmask as other codecs for API uniformity;
  /// only semantically relevant bits (e.g. `XformOptions.crop`) affect behavior.
  /// [flags] is reserved for future use.
  @override
  Uint8List transform(
    Uint8List pngBytes, {
    TransformOp op = TransformOp.none,
    int options = XformOptions.none,
    int cropX = 0,
    int cropY = 0,
    int cropW = 0,
    int cropH = 0,
    int flags = Flags.none, // ignored
  }) {
    final inPtr = copyToNative(pngBytes);
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();

    try {
      final rc = _ik_png_transform_simple(
        inPtr,
        pngBytes.length,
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
      if (rc != 0) throw PngException(rc, readCString(err));
      final nativeBuf = outPtr.value;
      if (nativeBuf == ffi.nullptr) {
        throw PngException(-999, 'Transform returned null buffer');
      }
      return adoptNative(nativeBuf, outLen.value, _ikPngFreeFinalizer);
    } finally {
      freeAll([inPtr, outPtr, outLen, err]);
    }
  }
}

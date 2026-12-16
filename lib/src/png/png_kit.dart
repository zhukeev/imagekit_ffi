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
//   - `quality` is ignored (PNG is lossless). `compressionLevel`, `strategy` and
//     `filters` trade encoding time against size; left alone, the first two are
//     chosen from the picture.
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
import 'package:imagekit_ffi/src/core/native_codec.dart';
import 'package:meta/meta.dart';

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

/// How zlib codes the filtered rows in [PngKit.encode]. Every strategy is
/// lossless and gives a file any PNG reader opens; they differ in speed and
/// size.
enum PngStrategy {
  /// zlib's default: repeats found anywhere in the last 32 KB, then Huffman
  /// codes. The smallest on flat graphics, and the quickest files to decode.
  deflate(1),

  /// Deflate that skips short repeats, which filtered rows of a photograph
  /// are full of. libpng's own default when rows are filtered. Differs from
  /// [deflate] at levels 4–9 only.
  filtered(2),

  /// Runs of one byte and Huffman codes. Ignores the level.
  rle(3),

  /// Huffman codes only. Ignores the level. On photographs it is the fastest
  /// and often the smallest as well.
  huffman(4);

  const PngStrategy(this.value);

  /// The glue's `IK_PNG_STRATEGY_*` value.
  final int value;
}

final class PngKit extends ImageCodec with FfiHelpers implements NativeCodec {
  /// The glue's `IK_PNG_LEVEL_AUTO` and `IK_PNG_STRATEGY_AUTO`.
  static const int _levelFromPicture = -1;
  static const int _strategyNotGiven = 0;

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
    try {
      final picture = decodeNative(
        png,
        pngBytes.length,
        pixelFormat: pixelFormat,
      );
      return adoptMalloced(
        picture.pixels,
        picture.width * picture.height * pixelFormat.bytesPerPixel,
      );
    } finally {
      freeAll([png]);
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
    final header = _header(data, length);
    final out = allocOut(
      header.width * header.height * pixelFormat.bytesPerPixel,
    );
    final err = allocBuf();
    try {
      final rc = _ik_png_decode_to_pixels(
        data,
        length,
        out,
        0, // tight pitch
        header.width,
        header.height,
        pixelFormat.value,
        err,
        errCap,
      );
      if (rc != 0) throw PngException(rc, readCString(err));
      return (pixels: out, width: header.width, height: header.height);
    } catch (_) {
      freeAll([out]);
      rethrow;
    } finally {
      freeAll([err]);
    }
  }

  /// Encodes a raw pixel buffer to PNG bytes.
  ///
  /// PNG is lossless, so its settings only trade encoding time against file
  /// size. Left alone, the level and the strategy are chosen from the
  /// picture: a few of its rows are compressed in several ways first, and
  /// the sizes decide.
  ///
  /// Parameters:
  /// - [pixelFormat]: one of the supported formats (e.g. RGBA, RGB).
  /// - [subsampling]: ignored (PNG does not subsample chroma).
  /// - [quality]: ignored (PNG is lossless).
  /// - [compressionLevel]: zlib level 0..9. Left out, it is 4, or 6 where 4
  ///   would cost over 12 % in size (smooth shading, text) and for a
  ///   picture under 128 pixels on a side, which is not sampled. Given, it
  ///   is used as it is: 9 is very slow for a few percent, 0 stores the rows
  ///   uncompressed.
  /// - [strategy]: how zlib codes the rows. Left out together with
  ///   [compressionLevel], it is [PngStrategy.huffman] or [PngStrategy.rle]
  ///   where the samples come out no larger than with deflate, as they do on
  ///   photographs, and [PngStrategy.deflate] otherwise. Left out next to an
  ///   explicit [compressionLevel], it is libpng's own default
  ///   ([PngStrategy.filtered] when rows are filtered): the file is what
  ///   libpng writes at that level when nothing else is set.
  /// - [filters]: a [PngFilters] mask; defaults to [PngFilters.adaptive].
  /// - [pitchBytes]: row stride in bytes; defaults to `width * bpp`.
  /// - [flags]: reserved for future use.
  ///
  /// A file coded with Huffman codes or RLE decodes 10–20 % slower than a
  /// deflate one. For a file that is written once and read many times, pass
  /// `strategy: PngStrategy.deflate`; the level is still chosen for you.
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
    int? compressionLevel,
    int filters = PngFilters.adaptive,
    PngStrategy? strategy,
  }) {
    if (compressionLevel != null &&
        (compressionLevel < 0 || compressionLevel > 9)) {
      throw RangeError.range(compressionLevel, 0, 9, 'compressionLevel');
    }
    if (filters & ~PngFilters.adaptive != 0 || filters == 0) {
      throw ArgumentError.value(filters, 'filters', 'Use PngFilters bits');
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
      return _encode(
        inPtr,
        width,
        height,
        pixelFormat,
        pitch,
        compressionLevel,
        filters,
        strategy,
      );
    } finally {
      freeAll([inPtr]);
    }
  }

  /// Encodes as [encode] does with its level, strategy and filters left
  /// alone.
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
  }) => _encode(
    pixels,
    width,
    height,
    pixelFormat,
    pitchBytes,
    null,
    PngFilters.adaptive,
    null,
  );

  Uint8List _encode(
    ffi.Pointer<ffi.Uint8> pixels,
    int width,
    int height,
    PixelFormat pixelFormat,
    int pitch,
    int? compressionLevel,
    int filters,
    PngStrategy? strategy,
  ) {
    const int interlaceNone = 0; // non-interlaced
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();

    try {
      final rc = _ik_png_encode_from_pixels_ex(
        pixels,
        width,
        pitch,
        height,
        pixelFormat.value,
        compressionLevel ?? _levelFromPicture,
        filters,
        interlaceNone,
        strategy?.value ?? _strategyNotGiven,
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
      freeAll([outPtr, outLen, err]);
    }
  }

  /// Applies simple pixel-domain transforms to a PNG and returns a new PNG.
  ///
  /// The result is encoded as [encode] does with its default level and
  /// strategy, and carries an sRGB chunk.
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

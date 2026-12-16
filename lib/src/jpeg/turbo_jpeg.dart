import 'dart:ffi' as ffi;
import 'dart:typed_data';
import 'package:ffi/ffi.dart' as cstr;
import 'package:imagekit_ffi/src/core/ffi_utils.dart';
import 'package:imagekit_ffi/src/core/imagekit_core.dart';
import 'package:imagekit_ffi/src/core/native_codec.dart';
import 'package:meta/meta.dart';

part 'bindings.dart';

/* ========================== High-level API ========================== */

/// How far [TurboJpeg.decodeScaled] shrinks the picture while decoding.
enum JpegScale {
  /// Full size, as [TurboJpeg.decode] gives.
  full(1),

  /// Half the width and height: a quarter of the pixels.
  half(2),

  /// A quarter of the width and height.
  quarter(4),

  /// An eighth of the width and height: one pixel for each 8×8 block.
  eighth(8);

  const JpegScale(this.denominator);

  /// The picture's sides are divided by this.
  final int denominator;

  /// A side of [size] pixels after scaling. Rounded up, as the decoder does.
  int scaled(int size) => (size + denominator - 1) ~/ denominator;

  /// The strongest reduction that leaves a [width]×[height] picture at least
  /// [minWidth] wide and [minHeight] high: decode with it, then resize the
  /// rest of the way. [full] if the picture is already smaller than that.
  static JpegScale atLeast(
    int width,
    int height, {
    int minWidth = 1,
    int minHeight = 1,
  }) {
    for (final scale in const [eighth, quarter, half]) {
      if (scale.scaled(width) >= minWidth &&
          scale.scaled(height) >= minHeight) {
        return scale;
      }
    }
    return full;
  }
}

/// @override, stateless API for JPEG ⇄ pixels and lossless transforms.
///
/// The methods create/destroy native handles per call, which is simple and
/// usually fast enough. If you need to process thousands of images per second,
/// we can later add a “session” API that reuses handles.
final class TurboJpeg extends ImageCodec
    with FfiHelpers
    implements NativeCodec {
  @override
  int get errCap => 512;

  /// Returns the human-readable libjpeg-turbo version (e.g. `"2.1.5"`).
  @override
  String versionString() {
    final buf = allocBuf();
    try {
      final rc = _tjx_version_str(buf, errCap);
      if (rc != 0) return 'unknown';
      return readCString(buf);
    } finally {
      freeAll([buf]);
    }
  }

  /// Returns numeric libjpeg-turbo version (e.g. `2000000 == 2.0.0`).
  int versionInt() => _tjx_version_int();

  /// Parses width/height/subsampling/colorspace using a short-lived decoder.
  ///
  /// This does **not** decode pixel data.
  @override
  Header getHeader(Uint8List jpegBytes) {
    final jpg = copyToNative(jpegBytes);
    try {
      return _header(jpg, jpegBytes.length);
    } finally {
      freeAll([jpg]);
    }
  }

  /// Header of a JPEG already in native memory (no extra copy).
  Header _header(ffi.Pointer<ffi.Uint8> jpg, int len) {
    final raw = _rawHeader(jpg, len);
    return Header(
      width: raw.width,
      height: raw.height,
      // By value, not by index: a TJSAMP this enum does not know must be an
      // error the caller can catch.
      subsampling: Subsampling.values.firstWhere(
        (s) => s.value == raw.subsamp,
        orElse: () => throw TurboJpegException(
          -7,
          'Unsupported chroma subsampling (TJSAMP ${raw.subsamp})',
        ),
      ),
      colorspace: raw.colorspace,
    );
  }

  /// Header fields as TurboJPEG reports them (`TJSAMP_*`, `TJCS_*`).
  ({int width, int height, int subsamp, int colorspace}) _rawHeader(
    ffi.Pointer<ffi.Uint8> jpg,
    int len,
  ) {
    final w = cstr.calloc<ffi.Int32>();
    final h = cstr.calloc<ffi.Int32>();
    final ss = cstr.calloc<ffi.Int32>();
    final cs = cstr.calloc<ffi.Int32>();
    final err = allocBuf();
    final dec = _tjx_init_decompress(err, errCap);
    if (dec == ffi.nullptr) {
      final msg = readCString(err);
      freeAll([w, h, ss, cs, err]);
      throw TurboJpegException(-100, 'tjx_init_decompress failed: $msg');
    }
    try {
      final rc = _tjx_decompress_header3(
        dec,
        jpg,
        len,
        w,
        h,
        ss,
        cs,
        err,
        errCap,
      );
      if (rc != 0) {
        throw TurboJpegException(rc, readCString(err));
      }
      return (
        width: w.value,
        height: h.value,
        subsamp: ss.value,
        colorspace: cs.value,
      );
    } finally {
      _tjx_destroy(dec);
      freeAll([w, h, ss, cs, err]);
    }
  }

  /// Decodes a JPEG into a tightly-packed buffer in the requested [pixelFormat].
  ///
  /// The returned `Uint8List` length is `width * height * pixelFormat.bytesPerPixel`.
  /// If you need a custom row stride, pass [Flags.bottomUp] and post-process as needed.
  @override
  Uint8List decode(
    Uint8List jpegBytes, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    int flags = Flags.fastDct,
  }) => _decode(jpegBytes, pixelFormat, flags, JpegScale.full).pixels;

  /// Decodes a JPEG at a fraction of its size: 1/2, 1/4 or 1/8 of the width
  /// and height.
  ///
  /// The decoder produces the smaller picture itself and never builds the
  /// full-size one: the result takes 4, 16 or 64 times less memory, and
  /// there is less left for a resize to do. It is the way to make a
  /// thumbnail or a preview of a large photo. The result is as smooth as an
  /// area-averaged downscale.
  ///
  /// Decoding takes 10–40 % less time than [decode], not a fraction of it:
  /// reading the compressed data is most of the work, and that is the same
  /// at any scale.
  ///
  /// Returns the pixels, tightly packed in [pixelFormat], with their size:
  /// each side of the JPEG divided by the scale and rounded up.
  /// [JpegScale.atLeast] picks the scale for a wanted size.
  ({Uint8List pixels, int width, int height}) decodeScaled(
    Uint8List jpegBytes, {
    required JpegScale scale,
    PixelFormat pixelFormat = PixelFormat.rgba,
    int flags = Flags.fastDct,
  }) => _decode(jpegBytes, pixelFormat, flags, scale);

  ({Uint8List pixels, int width, int height}) _decode(
    Uint8List jpegBytes,
    PixelFormat pixelFormat,
    int flags,
    JpegScale scale,
  ) {
    final jpg = copyToNative(jpegBytes);
    try {
      final header = _header(jpg, jpegBytes.length);
      final picture = _decodeNative(
        jpg,
        jpegBytes.length,
        header,
        pixelFormat,
        flags,
        scale,
      );
      return (
        pixels: adoptMalloced(
          picture.pixels,
          picture.width * picture.height * pixelFormat.bytesPerPixel,
        ),
        width: picture.width,
        height: picture.height,
      );
    } finally {
      freeAll([jpg]);
    }
  }

  /// Decodes the JPEG at [jpg], whose [header] was read already, at [scale].
  NativePicture _decodeNative(
    ffi.Pointer<ffi.Uint8> jpg,
    int len,
    Header header,
    PixelFormat pixelFormat,
    int flags,
    JpegScale scale,
  ) {
    // TurboJPEG picks the scaling factor from the output size it is given.
    final width = scale.scaled(header.width);
    final height = scale.scaled(header.height);
    final out = allocOut(width * height * pixelFormat.bytesPerPixel);
    final err = allocBuf();

    final dec = _tjx_init_decompress(err, errCap);
    if (dec == ffi.nullptr) {
      final msg = readCString(err);
      freeAll([out, err]);
      throw TurboJpegException(-100, 'tjx_init_decompress failed: $msg');
    }

    try {
      final rc = _tjx_decompress_to_rgb(
        dec,
        jpg,
        len,
        out,
        0, // tight pitch
        width,
        height,
        pixelFormat.value,
        flags,
        err,
        errCap,
      );
      if (rc != 0) {
        throw TurboJpegException(rc, readCString(err));
      }
      return (pixels: out, width: width, height: height);
    } catch (_) {
      freeAll([out]);
      rethrow;
    } finally {
      _tjx_destroy(dec);
      freeAll([err]);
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
    final scale = minWidth > 0 || minHeight > 0
        ? JpegScale.atLeast(
            header.width,
            header.height,
            minWidth: minWidth < 1 ? 1 : minWidth,
            minHeight: minHeight < 1 ? 1 : minHeight,
          )
        : JpegScale.full;
    return _decodeNative(
      data,
      length,
      header,
      pixelFormat,
      flags ?? Flags.fastDct,
      scale,
    );
  }

  /// Encodes a raw pixel buffer into a JPEG.
  ///
  /// - [pixels] must contain at least `height * pitchBytes` bytes, where
  ///   `pitchBytes = (pitchBytes ?? width * pixelFormat.bytesPerPixel)`.
  /// - [quality] is clamped to 1..100.
  /// - Use [subsampling] to select output chroma format (e.g. 4:2:0 for smaller files).
  ///
  /// Throws [ArgumentError] if the size is not positive or more than 2^28
  /// pixels, if [pitchBytes] is shorter than a row, or if [pixels] is too
  /// short.
  @override
  Uint8List encode(
    Uint8List pixels,
    int width,
    int height, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    Subsampling subsampling = Subsampling.y420,
    int quality = 90,
    int flags = Flags.fastDct,
    int? pitchBytes,
  }) {
    if (quality < 1 || quality > 100) {
      throw ArgumentError.value(quality, 'quality', 'Expected 1..100');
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
        flags: flags,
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
    if (quality < 1 || quality > 100) {
      throw ArgumentError.value(quality, 'quality', 'Expected 1..100');
    }
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();

    final enc = _tjx_init_compress(err, errCap);
    if (enc == ffi.nullptr) {
      final msg = readCString(err);
      freeAll([outPtr, outLen, err]);
      throw TurboJpegException(-100, 'tjx_init_compress failed: $msg');
    }

    try {
      final rc = _tjx_compress_from_rgb(
        enc,
        pixels,
        width,
        pitchBytes,
        height,
        pixelFormat.value,
        outPtr,
        outLen,
        (subsampling ?? Subsampling.y420).value,
        quality,
        flags ?? Flags.fastDct,
        err,
        errCap,
      );
      if (rc != 0) {
        throw TurboJpegException(rc, readCString(err));
      }
      final nativeBuf = outPtr.value;
      if (nativeBuf == ffi.nullptr) {
        throw TurboJpegException(-999, 'Native encoder returned null buffer');
      }
      return adoptNative(nativeBuf, outLen.value, _tjxFreeFinalizer);
    } finally {
      _tjx_destroy(enc);
      freeAll([outPtr, outLen, err]);
    }
  }

  /// Lossless transform (rotate/flip/transpose/transverse and/or crop) in the JPEG domain.
  ///
  /// **MCU alignment:** Lossless ops operate on MCU blocks. Use:
  /// - `options |= XformOptions.perfect` to **fail** if not perfectly aligned (no trimming).
  /// - `options |= XformOptions.trim` to allow trimming of partial MCUs at edges.
  ///
  /// For cropping, add `options |= XformOptions.crop` and set [cropX]/[cropY]/[cropW]/[cropH].
  @override
  Uint8List transform(
    Uint8List jpegBytes, {
    TransformOp op = TransformOp.none,
    int options = XformOptions.none,
    int cropX = 0,
    int cropY = 0,
    int cropW = 0,
    int cropH = 0,
    int flags = Flags.accurateDct, // typical default for transforms
  }) {
    final inPtr = copyToNative(jpegBytes);
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();

    try {
      final rc = _tjx_transform_simple(
        inPtr,
        jpegBytes.length,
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
      if (rc != 0) {
        throw TurboJpegException(rc, readCString(err));
      }

      final nativeBuf = outPtr.value;
      if (nativeBuf == ffi.nullptr) {
        throw TurboJpegException(-999, 'Transform returned null buffer');
      }

      return adoptNative(nativeBuf, outLen.value, _tjxFreeFinalizer);
    } finally {
      freeAll([inPtr, outPtr, outLen, err]);
    }
  }

  /// Shortcut for 90° rotation. Set [perfect] to require MCU-perfect rotation (no trimming).
  Uint8List rotate90(Uint8List jpg, {bool perfect = false, int flags = 0}) =>
      transform(
        jpg,
        op: TransformOp.rot90,
        options: perfect ? XformOptions.perfect : 0,
        flags: flags,
      );

  /// Shortcut for 180° rotation.
  Uint8List rotate180(Uint8List jpg, {bool perfect = false, int flags = 0}) =>
      transform(
        jpg,
        op: TransformOp.rot180,
        options: perfect ? XformOptions.perfect : 0,
        flags: flags,
      );

  /// Shortcut for 270° rotation.
  Uint8List rotate270(Uint8List jpg, {bool perfect = false, int flags = 0}) =>
      transform(
        jpg,
        op: TransformOp.rot270,
        options: perfect ? XformOptions.perfect : 0,
        flags: flags,
      );

  /// Horizontal flip (lossless).
  Uint8List flipH(Uint8List jpg, {bool perfect = false, int flags = 0}) =>
      transform(
        jpg,
        op: TransformOp.hflip,
        options: perfect ? XformOptions.perfect : 0,
        flags: flags,
      );

  /// Vertical flip (lossless).
  Uint8List flipV(Uint8List jpg, {bool perfect = false, int flags = 0}) =>
      transform(
        jpg,
        op: TransformOp.vflip,
        options: perfect ? XformOptions.perfect : 0,
        flags: flags,
      );

  /// Matrix transpose (swap X and Y), lossless.
  Uint8List transpose(Uint8List jpg, {bool perfect = false, int flags = 0}) =>
      transform(
        jpg,
        op: TransformOp.transpose,
        options: perfect ? XformOptions.perfect : 0,
        flags: flags,
      );

  /// Matrix transverse (reverse across secondary diagonal), lossless.
  Uint8List transverse(Uint8List jpg, {bool perfect = false, int flags = 0}) =>
      transform(
        jpg,
        op: TransformOp.transverse,
        options: perfect ? XformOptions.perfect : 0,
        flags: flags,
      );

  /// Lossless crop (optionally MCU-safe).
  ///
  /// - Set [trim] to allow boundary trimming.
  /// - Set [perfect] to require perfect MCU alignment (will throw otherwise).
  /// - Set [gray] to force grayscale during transform.
  Uint8List crop(
    Uint8List jpg, {
    required int x,
    required int y,
    required int w,
    required int h,
    bool trim = true,
    bool perfect = false,
    bool gray = false,
    int flags = 0,
  }) {
    var opts = XformOptions.crop;
    if (trim) opts |= XformOptions.trim;
    if (perfect) opts |= XformOptions.perfect;
    if (gray) opts |= XformOptions.gray;

    return transform(
      jpg,
      op: TransformOp.none,
      options: opts,
      cropX: x,
      cropY: y,
      cropW: w,
      cropH: h,
      flags: flags,
    );
  }

  /// JPEG → planar **YUV420** (Y, U, V planes).
  ///
  /// The returned planes are tightly packed, with the sizes given by
  /// [yuv420PlaneSizes] and the strides given by [yuv420Strides]: `y` is
  /// `width × height`, `u` and `v` are
  /// `((width + 1) ~/ 2) × ((height + 1) ~/ 2)`.
  ///
  /// The result is 4:2:0 whatever the JPEG itself uses: other chroma
  /// subsamplings (4:4:4, 4:2:2, …) are converted, and a grayscale JPEG gets
  /// neutral chroma (128). CMYK and RGB-encoded JPEGs are rejected.
  ({Uint8List y, Uint8List u, Uint8List v}) decodeToYuv420(
    Uint8List jpegBytes, {
    int flags = Flags.fastDct,
  }) {
    final jpg = copyToNative(jpegBytes);
    final int width, height;
    try {
      // Not _header: only the size is needed, in any subsampling.
      final raw = _rawHeader(jpg, jpegBytes.length);
      width = raw.width;
      height = raw.height;
    } catch (_) {
      freeAll([jpg]);
      rethrow;
    }
    final (yStride, uStride, vStride) = yuv420Strides(width);
    final (ySize, uSize, vSize) = yuv420PlaneSizes(width, height);

    var y = allocOut(ySize);
    var u = allocOut(uSize);
    var v = allocOut(vSize);
    final err = allocBuf();

    final dec = _tjx_init_decompress(err, errCap);
    if (dec == ffi.nullptr) {
      final msg = readCString(err);
      freeAll([jpg, y, u, v, err]);
      throw TurboJpegException(-100, 'tjx_init_decompress failed: $msg');
    }

    try {
      final rc = _tjx_decompress_to_i420(
        dec,
        jpg,
        jpegBytes.length,
        y,
        yStride,
        u,
        uStride,
        v,
        vStride,
        width,
        height,
        flags,
        err,
        errCap,
      );
      if (rc != 0) throw TurboJpegException(rc, readCString(err));

      final planes = (
        y: adoptMalloced(y, ySize),
        u: adoptMalloced(u, uSize),
        v: adoptMalloced(v, vSize),
      );
      y = u = v = ffi.nullptr; // now owned by `planes`
      return planes;
    } finally {
      _tjx_destroy(dec);
      freeAll([jpg, y, u, v, err]);
    }
  }

  /// Planar **YUV420** → JPEG.
  ///
  /// Supply tightly packed planes as returned by [decodeToYuv420] or created using
  /// [yuv420PlaneSizes] and [yuv420Strides].
  Uint8List compressFromYuv420Planes(
    Uint8List y,
    Uint8List u,
    Uint8List v,
    int width,
    int height, {
    int quality = 90,
    int flags = Flags.fastDct,
  }) {
    final (yStride, uStride, vStride) = yuv420Strides(width);
    final (ySize, uSize, vSize) = yuv420PlaneSizes(width, height);
    if (y.length < ySize || u.length < uSize || v.length < vSize) {
      throw ArgumentError('Invalid plane sizes for $width×$height (YUV420).');
    }

    final yP = copyToNative(y, len: ySize);
    final uP = copyToNative(u, len: uSize);
    final vP = copyToNative(v, len: vSize);
    try {
      return _compressPlanes(
        yP,
        yStride,
        uP,
        uStride,
        vP,
        vStride,
        width,
        height,
        quality,
        flags,
      );
    } finally {
      freeAll([yP, uP, vP]);
    }
  }

  /// Planar **YUV420** → JPEG from native pointers (zero-copy ingest).
  ///
  /// The caller owns the pointed-to memory, which must stay valid for the
  /// duration of the call. Strides are in bytes, so strided source planes
  /// (e.g. a camera ring buffer) can be passed directly without repacking.
  ///
  /// Each stride must be `0` (tightly packed) or at least the plane width:
  /// `width` for Y and `(width + 1) ~/ 2` for U/V. Negative (bottom-up)
  /// strides are not supported. Each plane must hold at least
  /// `stride * planeHeight` bytes (`planeHeight` = `height` for Y,
  /// `(height + 1) ~/ 2` for U/V); this cannot be checked from Dart.
  ///
  /// Throws [ArgumentError] for null pointers, non-positive dimensions,
  /// strides smaller than the plane width, or values outside int32 range.
  Uint8List compressFromYuv420PlanesPtr(
    ffi.Pointer<ffi.Uint8> y,
    int yStride,
    ffi.Pointer<ffi.Uint8> u,
    int uStride,
    ffi.Pointer<ffi.Uint8> v,
    int vStride,
    int width,
    int height, {
    int quality = 90,
    int flags = Flags.fastDct,
  }) {
    const int32Max = 0x7fffffff;
    if (y == ffi.nullptr || u == ffi.nullptr || v == ffi.nullptr) {
      throw ArgumentError('YUV plane pointers must not be null.');
    }
    if (width <= 0 || height <= 0 || width > int32Max || height > int32Max) {
      throw ArgumentError('Invalid dimensions $width×$height.');
    }
    final chromaWidth = (width + 1) ~/ 2;
    void checkStride(String name, int stride, int minWidth) {
      if (stride < 0 || stride > int32Max) {
        throw ArgumentError.value(stride, name, 'must be in 0..$int32Max');
      }
      if (stride != 0 && stride < minWidth) {
        throw ArgumentError.value(
          stride,
          name,
          'must be 0 or >= plane width ($minWidth)',
        );
      }
    }

    checkStride('yStride', yStride, width);
    checkStride('uStride', uStride, chromaWidth);
    checkStride('vStride', vStride, chromaWidth);

    return _compressPlanes(
      y,
      yStride,
      u,
      uStride,
      v,
      vStride,
      width,
      height,
      quality,
      flags,
    );
  }

  Uint8List _compressPlanes(
    ffi.Pointer<ffi.Uint8> yP,
    int yStride,
    ffi.Pointer<ffi.Uint8> uP,
    int uStride,
    ffi.Pointer<ffi.Uint8> vP,
    int vStride,
    int width,
    int height,
    int quality,
    int flags,
  ) {
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();

    final enc = _tjx_init_compress(err, errCap);
    if (enc == ffi.nullptr) {
      final msg = readCString(err);
      freeAll([outPtr, outLen, err]);
      throw TurboJpegException(-100, 'tjx_init_compress failed: $msg');
    }

    try {
      final rc = _tjx_compress_from_i420(
        enc,
        yP,
        yStride,
        uP,
        uStride,
        vP,
        vStride,
        width,
        height,
        outPtr,
        outLen,
        quality,
        flags,
        err,
        errCap,
      );
      if (rc != 0) throw TurboJpegException(rc, readCString(err));

      final nativeBuf = outPtr.value;
      if (nativeBuf == ffi.nullptr) {
        throw TurboJpegException(
          -999,
          'Native compressor returned null buffer',
        );
      }
      return adoptNative(nativeBuf, outLen.value, _tjxFreeFinalizer);
    } finally {
      _tjx_destroy(enc);
      freeAll([outPtr, outLen, err]);
    }
  }

  /* ---------- YUV 4:2:0 helpers ---------- */

  /// Returns `(yStride, uStride, vStride)` for **YUV420** given an image [width].
  (int yStride, int uStride, int vStride) yuv420Strides(int width) =>
      (width, (width + 1) >> 1, (width + 1) >> 1);

  /// Returns `(ySize, uSize, vSize)` for **YUV420** given [width] and [height].
  ///
  /// Useful for pre-allocating planes for camera/video pipelines.
  (int ySize, int uSize, int vSize) yuv420PlaneSizes(int width, int height) {
    final y = width * height;
    final cw = (width + 1) >> 1;
    final ch = (height + 1) >> 1;
    final u = cw * ch;
    final v = cw * ch;
    return (y, u, v);
  }
}

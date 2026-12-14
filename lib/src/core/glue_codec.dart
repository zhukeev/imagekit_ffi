import 'dart:ffi' as ffi;
import 'dart:typed_data';

import 'package:ffi/ffi.dart' as cstr;

import 'ffi_utils.dart';
import 'imagekit_core.dart';
import 'rgba_transform.dart';

typedef NativeBytes = ffi.Pointer<ffi.Uint8>;
typedef NativeOut = ffi.Pointer<ffi.Pointer<ffi.Uint8>>;
typedef NativeLen = ffi.Pointer<ffi.Int64>;

/// Shared plumbing for codecs whose C glue follows the `ik_<codec>_*`
/// convention:
///
/// ```c
/// int ik_x_version_str(uint8_t *out, int cap);
/// int ik_x_get_info(const uint8_t *d, int len, int *w, int *h, char *err, int cap);
/// int ik_x_decode(const uint8_t *d, int len, uint8_t *out, int stride,
///                 int w, int h, int pixel_format, char *err, int cap);
/// int ik_x_encode(const uint8_t *px, int w, int h, int stride, int pixel_format,
///                 /* codec options */, uint8_t **out, int64_t *out_len,
///                 char *err, int cap);
/// void ik_x_free(void *p);
/// ```
///
/// Subclasses bind those functions; this class does the memory handling.
/// Results are returned without copying (see [FfiHelpers.adoptNative]).
abstract base class GlueCodec extends ImageCodec with FfiHelpers {
  int nativeVersion(NativeBytes out, int cap);

  int nativeInfo(
    NativeBytes data,
    int len,
    ffi.Pointer<ffi.Int32> w,
    ffi.Pointer<ffi.Int32> h,
    NativeBytes err,
    int cap,
  );

  int nativeDecode(
    NativeBytes data,
    int len,
    NativeBytes out,
    int stride,
    int w,
    int h,
    int pixelFormat,
    NativeBytes err,
    int cap,
  );

  /// The codec's `ik_x_free` as a finalizer.
  ffi.Pointer<ffi.NativeFinalizerFunction> get nativeFree;

  /// Codec-specific exception.
  ImageKitException error(int code, String message);

  /// Reported in [Header.subsampling]; most formats here are full chroma.
  Subsampling get headerSubsampling => Subsampling.s444;

  @override
  String versionString() {
    final buf = allocBuf();
    try {
      return nativeVersion(buf, errCap) == 0 ? readCString(buf) : 'unknown';
    } finally {
      freeAll([buf]);
    }
  }

  @override
  Header getHeader(Uint8List data) {
    final p = copyToNative(data);
    try {
      return headerOf(p, data.length);
    } finally {
      freeAll([p]);
    }
  }

  /// Header of an image already in native memory.
  Header headerOf(NativeBytes data, int len) {
    final w = cstr.calloc<ffi.Int32>(), h = cstr.calloc<ffi.Int32>();
    final err = allocBuf();
    try {
      final rc = nativeInfo(data, len, w, h, err, errCap);
      if (rc != 0) throw error(rc, readCString(err));
      return Header(
        width: w.value,
        height: h.value,
        subsampling: headerSubsampling,
        colorspace: 0,
      );
    } finally {
      freeAll([w, h, err]);
    }
  }

  @override
  Uint8List decode(
    Uint8List data, {
    PixelFormat pixelFormat = PixelFormat.rgba,
    int flags = Flags.none,
  }) {
    final inp = copyToNative(data);
    var out = ffi.nullptr.cast<ffi.Uint8>();
    final err = allocBuf();
    try {
      final hdr = headerOf(inp, data.length);
      final outLen = hdr.width * hdr.height * pixelFormat.bytesPerPixel;
      out = allocOut(outLen);
      final rc = nativeDecode(
        inp,
        data.length,
        out,
        0,
        hdr.width,
        hdr.height,
        pixelFormat.value,
        err,
        errCap,
      );
      if (rc != 0) throw error(rc, readCString(err));
      final result = adoptMalloced(out, outLen);
      out = ffi.nullptr; // now owned by `result`
      return result;
    } finally {
      freeAll([inp, out, err]);
    }
  }

  /// Validates the pixel buffer, copies it to native memory and runs
  /// [call], which must invoke the codec's encode function with the given
  /// pixels/stride and output slots. Returns the encoded bytes.
  Uint8List encodeWith(
    Uint8List pixels,
    int width,
    int height,
    PixelFormat pixelFormat,
    int? pitchBytes,
    int Function(
      NativeBytes px,
      int stride,
      NativeOut out,
      NativeLen outLen,
      NativeBytes err,
    )
    call,
  ) {
    if (width <= 0 || height <= 0) {
      throw ArgumentError('Invalid dimensions $width×$height');
    }
    final pitch = pitchBytes ?? width * pixelFormat.bytesPerPixel;
    final required = pitch * height;
    if (pitch < width * pixelFormat.bytesPerPixel || pixels.length < required) {
      throw ArgumentError(
        'Pixel buffer too small: have=${pixels.length}, need=$required '
        'for $width×$height, pitch=$pitch, bpp=${pixelFormat.bytesPerPixel}',
      );
    }
    final inPtr = copyToNative(pixels, len: required);
    final outPtr = cstr.calloc<ffi.Pointer<ffi.Uint8>>();
    final outLen = cstr.calloc<ffi.Int64>();
    final err = allocBuf();
    try {
      final rc = call(inPtr, pitch, outPtr, outLen, err);
      if (rc != 0) throw error(rc, readCString(err));
      final buf = outPtr.value;
      if (buf == ffi.nullptr) {
        throw error(-999, 'Native encoder returned null buffer');
      }
      return adoptNative(buf, outLen.value, nativeFree);
    } finally {
      freeAll([inPtr, outPtr, outLen, err]);
    }
  }

  /// Decodes to RGBA, applies the transform in Dart and re-encodes with the
  /// codec's default options.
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
    final hdr = getHeader(data);
    final t = transformRgba(
      decode(data),
      hdr.width,
      hdr.height,
      op: op,
      options: options,
      cropX: cropX,
      cropY: cropY,
      cropW: cropW,
      cropH: cropH,
    );
    return encode(t.pixels, t.width, t.height);
  }
}
